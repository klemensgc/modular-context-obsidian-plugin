/** Sesja Codexa w usłudze przez prawdziwą drogę: monitor plików sesji (katalog Codexa w katalogu tymczasowym), magazyn
 *  sesji, prawdziwy sędzia z atrapą CLI (nagrany werdykt; prawdziwy claude nie startuje), karty na dysku, wspólny licznik
 *  Glauki. Karta Codexa powstaje dopiero po końcu tury (`task_complete`), wiersz dostaje temat i stan od Glauki,
 *  a wstrzyknięty kontekst i pola konta nie trafiają ani do wejścia modelu, ani na kartę. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cardId } from "./core/agent-card";
import { SessionStore } from "./session-store";
import { NOW, baseFixture, coreFromFixture } from "./testing/fixtures";
import { ACCOUNT, AGENTS_MD, APPROVED, INJECTED, USER_ID, rolloutLines } from "./testing/codex-rollout";
import type { DockCoreDeps } from "./dock-core";
import type { DockAgent } from "./core/dock-server";
import { rmTempWhenQuiet } from "./testing/rm-temp";

const SID = "019a0000-1111-7222-8333-444455556666";
const MARKERS = [INJECTED, ACCOUNT, USER_ID, APPROVED, AGENTS_MD, "secret-place", "rate_limits", "used_percent"];

async function until<T>(get: () => T | null | undefined | Promise<T | null | undefined>, ms = 20_000): Promise<T> {
  const end = Date.now() + ms;
  while (Date.now() < end) { const v = await get(); if (v) return v; await new Promise((r) => setTimeout(r, 25)); }
  assert.fail("warunek nie spełniony w czasie");
}

async function rig(t: { after(fn: () => void): void }, cwd: string, o: { noClaude?: boolean; glaukaOff?: boolean } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "mc-core-codex-card-"));
  const codexDir = join(dir, "codex");
  const day = join(codexDir, "sessions", "2026", "11", "20");
  mkdirSync(day, { recursive: true });
  const file = join(day, `rollout-2026-11-20T13-29-57-${SID}.jsonl`);
  writeFileSync(file, "");
  const bin = join(dir, "claude");
  writeFileSync(join(dir, "out.json"), JSON.stringify({ structured_output: { kind: "done_verified", topic: "Codex reply check",
    goal: "Reply with one word", done: ["Replied OK"], now: "Replied OK.", wants: "", nudge: "" } }));
  writeFileSync(bin, ["#!/bin/sh", `cat > "${dir}/payload-$$.txt"`, `cat "${join(dir, "out.json")}"`, ""].join("\n"));
  chmodSync(bin, 0o755);
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: SID, agent: "codex", at: NOW - 120_000, cwd, transcriptPath: file, source: "startup" });
  const over: Partial<DockCoreDeps> = {
    commanderFactory: undefined, judgeFactory: undefined, claudeBin: o.noClaude ? null : bin, judgeCacheFile: join(dir, "dock-judge.json"),
    journalDir: join(dir, "journal"), judgeDir: join(dir, "judge"), sessions, codexDir,
  };
  const { core, registry } = await coreFromFixture(baseFixture("codex-card", o.glaukaOff ? { master: { judge: false, nudges: false } } : {}), over);
  t.after(async () => { core.stop(); registry.stop(); await rmTempWhenQuiet(dir); });
  const lines = rolloutLines({ at: (i) => new Date(NOW - 60_000 + i * 1000).toISOString() });
  /** Czas zmiany pliku sesji = stan, dla którego Glauka pisze kartę. */
  const touch = (ms: number) => utimesSync(file, ms / 1000, ms / 1000);
  const row = () => core.listAgents().find((a) => a.sessionId === SID) ?? null;
  const payloads = () => readdirSync(dir).filter((f) => f.startsWith("payload-")).map((f) => readFileSync(join(dir, f), "utf8"));
  const cardFile = join(dir, "autopilot", "cards", `${cardId("codex", SID)}.json`);
  return { dir, file, core, lines, touch, row, payloads, cardFile };
}

test("Codex: karta po task_complete, wiersz z tematem i stanem od Glauki, ⌘R czyta jeszcze raz; wstrzyknięty kontekst i pola konta nigdzie", async (t) => {
  const s = await rig(t, "/Users/x/projects/app");
  // Tura w toku: wszystko poza końcem tury.
  const end = s.lines.findIndex((l) => l.includes('"task_complete"'));
  appendFileSync(s.file, s.lines.slice(0, end).join("\n") + "\n");
  s.touch(NOW - 10_000);
  const working = await until(() => { const a = s.row(); return a?.group === "working" ? a : null; });
  assert.equal(working.provider, "codex");
  await new Promise((r) => setTimeout(r, 1500));
  s.row();
  assert.equal(s.payloads().length, 0, "przed końcem tury Glauka nie czyta");
  assert.equal(existsSync(s.cardFile), false);
  assert.equal(((await s.core.agentCard(working.id, "get")).body.card as any).state, "none");
  // Koniec tury.
  appendFileSync(s.file, s.lines.slice(end).join("\n") + "\n");
  s.touch(NOW - 30_000);
  const done = await until(() => { const a = s.row(); return a?.name === "Codex reply check" ? a : null; }) as DockAgent;
  assert.equal(done.group, "done", "kropka agenta, który skończył, zostaje zielona");
  assert.equal(done.detail.text, "Replied OK.");
  assert.equal(done.verdict, "done_verified");
  assert.deepEqual(done.report, { topic: "Codex reply check", now: "Replied OK.", question: "" });
  // Werdykt jest w pamięci chwilę przed zapisem karty: do tego czasu widok mówi „reading”.
  const view = await until(async () => { const v = (await s.core.agentCard(done.id, "get")).body.card as any; return v.state === "fresh" ? v : null; });
  assert.equal(view.id, cardId("codex", SID));
  assert.equal(view.card.provider, "codex");
  assert.equal(view.card.topic, "Codex reply check");
  assert.equal(view.card.model, "gpt-6.1-terra");
  assert.equal(view.card.project, "app");
  const ps = s.payloads();
  assert.equal(ps.length, 1);
  assert.match(ps[0], /USER: Reply with the single word OK\./);
  assert.match(ps[0], /AGENT: OK/);
  const disk = readFileSync(s.cardFile, "utf8");
  for (const m of MARKERS) {
    assert.ok(!ps[0].includes(m), `wejście modelu bez: ${m}`);
    assert.ok(!disk.includes(m), `karta na dysku bez: ${m}`);
    assert.ok(!JSON.stringify(view).includes(m), `widok karty bez: ${m}`);
  }
  // Wspólny licznik Glauki: czytanie Codexa liczy się w kategorii card.
  const calls = JSON.parse(readFileSync(join(s.dir, "autopilot", "calls.json"), "utf8"));
  assert.ok(Object.values(calls.hours ?? {}).reduce((n: number, b: any) => n + (b?.card ?? 0), 0) >= 1);
  // ⌘R: czytanie na żądanie tej samej sesji Codexa.
  const r = await s.core.agentCard(done.id, "refresh");
  assert.equal(r.status, 200);
  assert.equal((r.body.card as any).state, "reading");
  await until(() => s.payloads().length === 2);
});

test("Codex w projekcie prywatnym: karta z samych faktów, czytanie na żądanie 403", async (t) => {
  const s = await rig(t, "/Users/x/finance/budget");
  appendFileSync(s.file, s.lines.join("\n") + "\n");
  s.touch(NOW - 30_000);
  const done = await until(() => { const a = s.row(); return a?.group === "done" ? a : null; });
  await until(() => existsSync(s.cardFile));
  const card = JSON.parse(readFileSync(s.cardFile, "utf8"));
  assert.equal(card.facts, "private");
  assert.equal(card.topic, "");
  assert.equal(card.provider, "codex");
  const view = (await s.core.agentCard(done.id, "get")).body.card as any;
  assert.equal(view.state, "private");
  assert.equal(view.card.topic, "");
  assert.equal((await s.core.agentCard(done.id, "refresh")).status, 403);
});

test("Codex u osoby bez Claude Code: stan needs-claude bez czytania na żądanie, model nie jest wołany", async (t) => {
  const s = await rig(t, "/Users/x/projects/app", { noClaude: true });
  appendFileSync(s.file, s.lines.join("\n") + "\n");
  s.touch(NOW - 30_000);
  const done = await until(() => { const a = s.row(); return a?.group === "done" ? a : null; });
  await new Promise((r) => setTimeout(r, 1500));
  s.row();
  const get = (await s.core.agentCard(done.id, "get")).body.card as any;
  assert.equal(get.state, "needs-claude");
  assert.equal(get.card, null);
  const ref = await s.core.agentCard(done.id, "refresh");
  assert.equal(ref.status, 200);
  assert.equal((ref.body.card as any).state, "needs-claude", "odświeżenie nie udaje czytania");
  assert.equal(s.payloads().length, 0);
  assert.equal(existsSync(s.cardFile), false);
});

test("Glauka wyłączona: sesja Codexa nie idzie do modelu — brak payloadu i karty, odświeżenie bez reading", async (t) => {
  const s = await rig(t, "/Users/x/projects/app", { glaukaOff: true });
  appendFileSync(s.file, s.lines.join("\n") + "\n");
  s.touch(NOW - 30_000);
  const done = await until(() => { const a = s.row(); return a?.group === "done" ? a : null; });
  // Kilka przeglądów tablicy po końcu tury: przy włączonej Glauce tu powstaje karta (pierwszy test).
  for (let i = 0; i < 6; i++) { s.row(); await new Promise((r) => setTimeout(r, 250)); }
  const ref = await s.core.agentCard(done.id, "refresh");
  assert.equal(ref.status, 200);
  assert.notEqual((ref.body.card as any).state, "reading");
  await new Promise((r) => setTimeout(r, 500));
  assert.equal(s.payloads().length, 0, "nic nie poszło do modelu");
  assert.equal(existsSync(s.cardFile), false, "brak karty na dysku");
  assert.notEqual(((await s.core.agentCard(done.id, "get")).body.card as any).state, "reading");
});
