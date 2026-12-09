/** Sejf 1A: podmiot (kontrakt §5) i prośby (cisza po odmowie, seria, łączenie, czekanie bez blokowania). */
import test from "node:test";
import assert from "node:assert/strict";
import { CwdCache, resolveSubject, subjectOf, within } from "./subject";
import { PendingBook } from "./pending";
import { labProcs, FakeClock } from "./testing/lab";
import { LIMITS } from "./wire";

const NOW = 1_795_000_000;

test("podmiot: agent = najbliższy proces agenta; człowiek = najstarszy przodek z tym samym terminalem", () => {
  const { table, peers } = labProcs();
  const procs = { get: (pid: number) => table.get(pid) };
  const a = subjectOf(peers.agentA, procs, NOW)!;
  assert.equal(a.kind, "agent");
  assert.equal(a.pid, 600);
  assert.equal(a.startedAtEst, NOW - 3000);
  const h = subjectOf(peers.human, procs, NOW)!;
  assert.equal(h.kind, "human");
  assert.equal(h.pid, 400);
});

test("szlif 7: start liczony od migawki tabeli, nie od chwili prośby — ten sam proces, ten sam szacunek", () => {
  const { table, peers } = labProcs();
  // Migawka zrobiona 7 s przed prośbą (obciążona maszyna): etime z migawki odejmujemy od JEJ czasu.
  const stale = { get: (pid: number) => table.get(pid), updatedAt: (NOW - 7) * 1000 };
  const fresh = { get: (pid: number) => table.get(pid), updatedAt: NOW * 1000 };
  const a1 = subjectOf(peers.agentA, stale, NOW)!;
  const a2 = subjectOf(peers.agentA, stale, NOW + 30)!;   // druga prośba 30 s później, ta sama migawka
  assert.equal(a1.startedAtEst, NOW - 7 - 3000);
  assert.equal(a2.startedAtEst, a1.startedAtEst, "bez dryfu o czas od migawki");
  // Migawka z przyszłości (zegar cofnięty) albo brak migawki: wracamy do bieżącej sekundy.
  assert.equal(subjectOf(peers.agentA, { ...fresh, updatedAt: (NOW + 99) * 1000 }, NOW)!.startedAtEst, NOW - 3000);
  assert.equal(subjectOf(peers.agentA, { get: fresh.get, updatedAt: 0 }, NOW)!.startedAtEst, NOW - 3000);
});

test("podmiot: niepewne rozpoznanie = brak podmiotu", () => {
  const { table, peers } = labProcs();
  const procs = { get: (pid: number) => table.get(pid) };
  assert.equal(subjectOf(peers.unknown, procs, NOW), null);
  assert.equal(subjectOf(peers.envAgent, procs, NOW), null, "agent tylko po środowisku");
  assert.equal(subjectOf(peers.humanNoTty, procs, NOW), null, "człowiek bez terminala");
  assert.equal(subjectOf(peers.supervisor, procs, NOW), null, "nadzorca nie jest podmiotem mo");
  assert.equal(subjectOf({ pid: 1, kind: "human", self: true, chain: [1] }, procs, NOW), null);
  assert.equal(subjectOf({ ...peers.agentA, chain: [610, 605, 999] }, procs, NOW), null, "dziura w tabeli procesów");
  const noEtime = new Map(table); noEtime.set(600, { ...table.get(600)!, elapsedSec: null });
  assert.equal(subjectOf(peers.agentA, { get: (p) => noEtime.get(p) }, NOW), null);
});

test("katalog roboczy: awaria lsof = null (zakres project nie pasuje), wynik pamiętany na pid + start", async () => {
  const { table, peers } = labProcs();
  let calls = 0;
  const cache = new CwdCache(async () => { calls++; throw new Error("lsof"); });
  const s = await resolveSubject(peers.agentA, { get: (p) => table.get(p) }, NOW, cache);
  assert.equal(s!.cwd, null);
  await resolveSubject(peers.agentA, { get: (p) => table.get(p) }, NOW, cache);
  assert.equal(calls, 1);
  assert.equal(within("/a/docs-private", "/a/docs"), false);
  assert.equal(within("/a/docs/x", "/a/docs/"), true);
  assert.equal(within("/a", "/"), false);
});

test("prośby: łączenie duplikatów, życie 30 min, cisza po odmowie 10 min, seria", async () => {
  const clock = new FakeClock();
  let changes = 0;
  const book = new PendingBook(() => clock.wallSec(), () => clock.monoMs(), () => changes++);
  const s = { kind: "agent" as const, agent: "claude" as const, pid: 600, startedAtEst: clock.wall - 3000, chain: [], callerPid: 610, cwd: null, label: null };
  const r = book.create({ subject: s, records: ["rec_00000000000000a1"], names: ["FAKE_TOKEN"], reveal: false, uses: null, reason: null, cmd: null, burst: 0 });
  assert.equal(book.find({ ...s, startedAtEst: s.startedAtEst + 1 }, ["rec_00000000000000a1"], false, null)?.id, r.id);
  assert.equal(book.find(s, ["rec_00000000000000a1"], true, null), undefined);
  // czekanie nie blokuje pętli: decyzja przychodzi w trakcie
  const waiting = book.wait(r.id, 10_000);
  setImmediate(() => book.decide(r.id, "denied", null));
  await waiting;
  assert.equal(book.get(r.id)!.state, "denied");
  assert.ok(book.cooldownFor(s, ["rec_00000000000000a1"]) > 590);
  clock.advance(LIMITS.deniedCooldownSec);
  assert.equal(book.cooldownFor(s, ["rec_00000000000000a1"]), 0);
  // Szlif 6: odmowa automatyczna aplikacji (`unverified`) nie zakłada ciszy — właściciel karty nie widział.
  const ru = book.create({ subject: s, records: ["rec_00000000000000a9"], names: ["Y"], reveal: false, uses: null, reason: null, cmd: null, burst: 0 });
  assert.equal(book.decide(ru.id, "unverified", null), true);
  assert.equal(book.get(ru.id)!.state, "unverified");
  assert.equal(book.cooldownFor(s, ["rec_00000000000000a9"]), 0);
  const r2 = book.create({ subject: s, records: ["rec_00000000000000a2"], names: ["X"], reveal: false, uses: null, reason: null, cmd: null, burst: 0 });
  clock.advance(LIMITS.requestLifeSec);
  assert.equal(book.get(r2.id)!.state, "expired");
  assert.equal(book.decide(r2.id, "granted", null), false, "wygasłej nie da się zatwierdzić");
  for (const n of [1, 2, 3, 4]) assert.equal(book.noteBurst(s, [`rec_000000000000000${n}`]), n);
  assert.equal(book.noteBurst(s, ["rec_0000000000000005"]), 5);
  assert.ok(changes > 0);
});
