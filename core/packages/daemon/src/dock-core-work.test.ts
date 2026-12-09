/** Archiwum pracy w usłudze: sesja znika z listy (koniec) → rejestr sesji zgłasza koniec → `DockCore` prosi o ostatnie
 *  czytanie karty, gdy karta nie zna końca rozmowy → wpis w `<autopilot>/vault/work` → karta robocza znika; wznowienie
 *  zasiewa kartę z wpisu. Atrapy źródeł z fixture'ów, karty i dziennik w katalogu tymczasowym, zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CardStore, cardId, emptyCard } from "./core/agent-card";
import type { JudgeRequest } from "./core/judge";
import { workArchiveFor } from "./core/work-archive";
import { coreFromFixture, scenarios } from "./testing/fixtures";
import { rmTempWhenQuiet } from "./testing/rm-temp";

function stubJudge(cards: CardStore, onWant: (r: JudgeRequest) => Promise<void> | void) {
  const reading = new Set<string>();
  const wants: JudgeRequest[] = [];
  return {
    wants,
    judge: {
      dir: "/nonexistent/judge", cards, get: () => null, stop: () => undefined,
      // Zwykłe czytanie żywych wierszy (consider) nie jest tematem tego testu: liczy się tylko prośba po końcu sesji.
      want: (r: JudgeRequest) => {
        if (!r.facts.startsWith("session ended")) return;
        wants.push(r); reading.add(r.sid); void Promise.resolve(onWant(r)).finally(() => reading.delete(r.sid));
      },
      stats: () => ({ queued: 0, running: 0, callsLastHour: 0, capPerHour: 60, lastAt: null }),
      isJudging: (sid: string) => reading.has(sid),
      readInfo: (sid: string) => ({ reading: reading.has(sid), limitUntil: null, limit: null }),
    },
  };
}

async function setup(t: { after(fn: () => void): void }, onWant: (cards: CardStore, r: JudgeRequest) => Promise<void> | void = () => undefined) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "mc-core-work-")));
  const fx = scenarios()[0];
  const journalDir = join(dir, "journal");
  const cards = new CardStore(join(dir, "autopilot", "cards"));
  const j = stubJudge(cards, (r) => onWant(cards, r));
  const { core, registry } = await coreFromFixture(fx, { judgeFactory: () => j.judge, journalDir });
  t.after(async () => { core.stop(); registry.stop(); await rmTempWhenQuiet(dir); });
  const row = core.listAgents().find((a) => a.group === "done" && a.sessionId)!;
  const sid = row.sessionId!;
  const sig = String(Math.round(fx.transcripts[sid]!.mtime));
  const archive = workArchiveFor(join(dir, "autopilot", "vault"));
  // Koniec sesji: następna świeża migawka bez tego agenta.
  const end = async () => {
    registry.observe(core.listAgents().filter((a) => a.sessionId !== sid), fx.now + 1000, true);
    await (core as unknown as { workQueue: Promise<void> }).workQueue;
  };
  return { core, fx, cards, sid, sig, archive, end, wants: j.wants };
}

test("koniec sesji: wpis w archiwum z karty (cel, wynik, projekt, czas), karta robocza znika; karta aktualna = bez dodatkowego czytania", async (t) => {
  const s = await setup(t);
  const id = cardId("claude", s.sid);
  await s.cards.put({ ...emptyCard(id), rev: 4, sig: s.sig, at: s.fx.now, project: "dock", turns: 9, files: ["src/a.ts"], commits: ["abc1234"],
    topic: "Dock parity tests", goal: "Make the widget rows match the board.", done: ["Parity test green"], kind: "done_verified" });
  await s.end();
  const l = await s.archive.list();
  assert.equal(l.total, 1);
  const e = l.entries[0]!;
  assert.equal(e.id, id); assert.equal(e.title, "Dock parity tests"); assert.equal(e.outcome, "done"); assert.equal(e.project, "dock");
  assert.equal(e.goal, "Make the widget rows match the board."); assert.equal(e.session, s.sid);
  assert.ok(e.ended >= s.fx.now, "czas końca z rejestru");
  assert.equal(s.wants.length, 0, "karta zna koniec rozmowy: bez wywołania modelu");
  assert.equal(await s.cards.get(id), null, "karta robocza zniknęła");
  assert.ok(!existsSync(join(s.cards.dir, `${id}.json`)));
});

test("koniec sesji z kartą, która nie zna końca rozmowy: jedno ostatnie czytanie, wpis z karty po nim", async (t) => {
  const s = await setup(t, async (cards, r) => {
    const id = cardId("claude", r.sid);
    const prev = (await cards.get(id))!;
    await cards.put({ ...prev, sig: r.sig, rev: prev.rev + 1, topic: "Dock parity, final", done: [...prev.done, "Pushed the branch"], kind: "done_claimed" });
  });
  const id = cardId("claude", s.sid);
  await s.cards.put({ ...emptyCard(id), rev: 2, sig: "older", at: 1, project: "dock", turns: 6, topic: "Dock parity", goal: "Parity.", done: ["Test"], kind: "working" });
  await s.end();
  assert.equal(s.wants.length, 1);
  assert.equal(s.wants[0]!.sid, s.sid); assert.equal(s.wants[0]!.sig, s.sig);
  const e = (await s.archive.list()).entries[0]!;
  assert.equal(e.title, "Dock parity, final"); assert.equal(e.outcome, "done");
  assert.deepEqual(e.done, ["Test", "Pushed the branch"]);
});

test("koniec sesji z kartą sekretu: wpis z samych faktów bez ostatniego czytania; sesja bez karty: bez wpisu", async (t) => {
  const s = await setup(t);
  const id = cardId("claude", s.sid);
  await s.cards.put({ ...emptyCard(id), rev: 2, sig: "older", at: 1, project: "dock", turns: 6, files: ["a.ts", "b.ts"], facts: "secret" });
  await s.end();
  assert.equal(s.wants.length, 0, "karta sekretu nie idzie drugi raz do modelu");
  const e = (await s.archive.list()).entries[0]!;
  assert.equal(e.facts, "secret"); assert.equal(e.title, "session · 6 turns, 2 files");
  assert.match(readFileSync(e.path, "utf8"), /This session contained a secret/);
  const t2 = await setup(t);
  await t2.end();
  assert.equal((await t2.archive.list()).total, 0);
});

test("wznowienie zasiewa kartę z wpisu, gdy karty roboczej już nie ma", async (t) => {
  const s = await setup(t);
  const id = cardId("claude", s.sid);
  await s.cards.put({ ...emptyCard(id), rev: 4, sig: s.sig, at: s.fx.now, project: "dock", turns: 9, topic: "Dock parity tests", goal: "Rows match.", kind: "done_verified" });
  await s.end();
  assert.equal(await s.cards.get(id), null);
  await (s.core as unknown as { seedCardFromWork(sid: string): Promise<void> }).seedCardFromWork(s.sid);
  const c = await s.cards.get(id);
  assert.equal(c?.topic, "Dock parity tests"); assert.equal(c?.goal, "Rows match."); assert.equal(c?.cursor, null);
});
