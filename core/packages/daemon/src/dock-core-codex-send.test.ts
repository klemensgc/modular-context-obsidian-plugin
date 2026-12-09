/** Wysyłka szkicu Glauki do sesji Codexa przez prawdziwą drogę usługi: monitor plików sesji (katalog Codexa w katalogu
 *  tymczasowym, nagrany zapis sesji), magazyn sesji z hookiem, który nazwał terminal, tabela procesów z jednym `codex` pod
 *  PTY terminala, atrapa hosta i ta sama funkcja `deliver`, którą dostaje Glauka (kliknięcie Send w aplikacji). Prawdziwy
 *  codex nie startuje: „Codex przyjął tekst” to dopisana do pliku sesji nowa tura. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, mkdirSync, mkdtempSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { GlaukaDrafts, reachOf } from "./core/glauka-draft";
import { GlaukaSent } from "./core/glauka-sent";
import { CODEX_SEND_BUDGET_MS, type DockCoreDeps } from "./dock-core";
import { ProcTable } from "./proc-table";
import { SessionStore } from "./session-store";
import { FakeHost } from "./testing/fake-host";
import { NOW, baseFixture, coreFromFixture } from "./testing/fixtures";
import { rolloutLines } from "./testing/codex-rollout";
import type { Commander, CommanderOptions } from "./core/commander";
import type { DockAgent } from "./core/dock-server";
import { rmTempWhenQuiet } from "./testing/rm-temp";

const SID = "019a0000-1111-7222-8333-444455556666";
const SID2 = "019a0000-9999-7222-8333-444455557777";
const TERM = "obsidian:1:1";
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  101     1 ??       S    10:00 python3 pty-helper.py",
  "  102   101 ttys001  S+   10:00 codex",
].join("\n");

async function until<T>(get: () => T | null | undefined | false, ms = 15_000): Promise<T> {
  const end = Date.now() + ms;
  while (Date.now() < end) { const v = get(); if (v) return v; await new Promise((r) => setTimeout(r, 25)); }
  assert.fail("warunek nie spełniony w czasie");
}

async function rig(t: { after(fn: () => void): void }, over: Partial<DockCoreDeps> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "mc-core-codex-send-"));
  const codexDir = join(dir, "codex");
  const day = join(codexDir, "sessions", "2026", "11", "20");
  mkdirSync(day, { recursive: true });
  const file = join(day, `rollout-2026-11-20T13-29-57-${SID}.jsonl`);
  const lines = rolloutLines({ at: (i) => new Date(NOW - 60_000 + i * 1000).toISOString() });
  writeFileSync(file, lines.join("\n") + "\n");
  utimesSync(file, (NOW - 30_000) / 1000, (NOW - 30_000) / 1000);
  const sessions = new SessionStore();
  sessions.dispatch({ kind: "session.start", sid: SID, agent: "codex", at: NOW - 120_000, cwd: "/Users/x/projects/app", transcriptPath: file,
    source: "startup", terminal: { mcTerminalId: TERM, termSessionId: null, termProgram: null } });
  const host = new FakeHost([{ viewNo: 1, active: 1, provider: "codex", sessions: [{ id: 1, pid: 101, cwd: "/Users/x/projects/app", name: "codex", editorEmpty: true }] }]);
  let opts: CommanderOptions | null = null;
  const commander = { cwd: null, close: () => undefined,
    capabilities: () => ({ name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, maxMessageChars: 4000, maxTargets: 8 }) } as unknown as Commander;
  const { core, registry } = await coreFromFixture(baseFixture("codex-send", { descendants: { "102>101": true } }), {
    host, sessions, codexDir, procTable: new ProcTable({ run: async () => PS }),
    commanderFactory: (o: CommanderOptions) => { opts = o; return commander; }, ...over,
  });
  t.after(async () => { core.stop(); registry.stop(); await rmTempWhenQuiet(dir); });
  /** Codex bierze tekst po Enterze: nowa tura w pliku sesji (czas tury po chwili wysyłki). */
  const startTurn = (at: number) => {
    const started = JSON.parse(lines.find((l) => l.includes('"task_started"'))!);
    started.timestamp = new Date(at).toISOString();
    started.ordinal = lines.length;
    appendFileSync(file, JSON.stringify(started) + "\n");
  };
  const row = () => core.listAgents().find((a) => a.sessionId === SID) ?? null;
  return { dir, core, host, file, sessions, startTurn, row, o: () => opts! };
}

/** Szkic Glauki na tej samej usłudze: `deliver` i `inputStatus` z opcji komendanta, dziennik wysłanych na dysku, model
 *  atrapą (prawdziwy claude nie startuje). Send = `GlaukaDrafts.send`, czyli to, co woła trasa `POST /api/glauka/draft/send`. */
function draftsOn(s: Awaited<ReturnType<typeof rig>>, to: string, prompt: string) {
  const sent = new GlaukaSent({ dir: join(s.dir, "sent-log"), tz: "Europe/Warsaw" });
  const drafts = new GlaukaDrafts({
    listAgents: () => s.core.listAgents(), sources: (rows) => rows.map((agent) => ({ agent })),
    deliver: (id, sid, p) => s.o().deliver(id, sid, p) as Promise<{ ok: boolean; message: string; say?: string }>,
    inputStatus: (id) => s.o().inputStatus!(id),
    model: async () => ({ say: "Asks Codex to run the tests.", prompt, to, lang: "en" }),
    available: () => true, sent, capturesDir: null, lookMode: "text", defaultLang: () => "en", now: () => NOW, tz: "Europe/Warsaw",
  });
  return { drafts, sent };
}

test("Codex w terminalu hosta: Send zapalony tylko dla bezczynnej sesji; tekst dochodzi raz, potwierdza go nowa tura w pliku; zajęta = odmowa z powodem", async (t) => {
  const s = await rig(t);
  const idle = await until(() => { const a = s.row(); return a?.canPrompt === true ? a : null; }) as DockAgent;
  assert.equal(idle.provider, "codex");
  const status = s.o().inputStatus!(idle.id);
  assert.deepEqual(status, { reason: null, target: "obsidian" });
  assert.equal(reachOf(idle, status, "Run the tests.", false).reach, "ok");
  // Codex przyjmuje tekst: Enter dochodzi do terminala, a w pliku sesji zaczyna się nowa tura.
  const submit = s.host.submit.bind(s.host);
  s.host.submit = async (termId, token) => { const r = await submit(termId, token); if (r.ok) s.startTurn(NOW + 500); return r; };
  const sent = await s.o().deliver(idle.id, SID, "Run the tests and tell me which fail.");
  assert.equal(sent.ok, true, JSON.stringify(sent));
  const typed = s.host.ops("type");
  assert.deepEqual(typed.map((o) => [o.termId, o.text, o.agent]), [[TERM, "Run the tests and tell me which fail.", "codex"]]);
  assert.equal(s.host.ops("submit").length, 1, "jeden Enter");
  // Tura trwa: druga wysyłka odmówiona z powodem, nic nie dopisane, Send zgaszony.
  const busy = await s.o().deliver(idle.id, SID, "And then push.") as { ok: boolean; say?: string };
  assert.equal(busy.ok, false);
  assert.match(busy.say ?? "", /is working/);
  assert.equal(s.host.ops("type").length, 1);
  const working = await until(() => { const a = s.row(); return a && a.canPrompt === false ? a : null; }) as DockAgent;
  const st = s.o().inputStatus!(working.id);
  assert.equal(st?.reason, "not-idle");
  assert.equal(reachOf(working, st, "And then push.", false).reach, "working");
});

test("Codex bez procesu pod PTY terminala (albo z dwoma): nic nie wiąże sesji z terminalem, Glauka nie pisze, podpowiedź zamiast przycisku", async (t) => {
  const s = await rig(t);
  // Najpierw ta sama sesja gotowa (plik sesji przeczytany, jeden `codex` pod PTY).
  const a = await until(() => { const r = s.row(); return r?.canPrompt === true ? r : null; }) as DockAgent;
  // Tabela procesów bez `codex` pod PTY: tylko kopiowanie.
  (s.core as unknown as { procTable: ProcTable }).procTable = new ProcTable({ run: async () => PS.split("\n").slice(0, 2).join("\n") });
  await (s.core as unknown as { procTable: ProcTable }).procTable.refresh();
  const st = s.o().inputStatus!(a.id);
  assert.equal(st?.reason, "unsupported-terminal");
  const reach = reachOf({ ...a, canPrompt: false }, st, "Run the tests.", false);
  assert.equal(reach.reach, "codex");
  assert.match(reach.reachText, /Copy the prompt/);
  const r = await s.o().deliver(a.id, SID, "Run the tests.") as { ok: boolean; say?: string };
  assert.equal(r.ok, false);
  assert.match(r.say ?? "", /Copy the prompt/);
  // Dwa niezależne `codex` pod tym samym PTY: nie wiadomo, który to ta sesja.
  const pt = s.core as unknown as { procTable: ProcTable };
  pt.procTable = new ProcTable({ run: async () => `${PS}\n  103   101 ttys001  S    10:00 codex` });
  await pt.procTable.refresh();
  assert.equal(s.o().inputStatus!(a.id)?.reason, "unsupported-terminal");
  // Jeden `codex` pod PTY znowu: ta sama sesja jest gotowa (to proces rozstrzygał, nie co innego).
  pt.procTable = new ProcTable({ run: async () => PS });
  await pt.procTable.refresh();
  assert.equal(s.o().inputStatus!(a.id)?.reason, null);
  assert.equal(s.host.ops("type").length, 0, "nic nie wpisane");
});

test("Codex: stary rekord bez SessionEnd i nowa sesja w tym samym terminalu — wysyłka do starego nic nie wpisuje; proces z identyfikatorem sesji rozstrzyga", async (t) => {
  const s = await rig(t);
  const old = await until(() => { const r = s.row(); return r?.canPrompt === true ? r : null; }) as DockAgent;
  // W tym samym terminalu startuje nowa sesja Codexa; stara nie wysłała SessionEnd (zabity proces), więc jej rekord żyje.
  s.sessions.dispatch({ kind: "session.start", sid: SID2, agent: "codex", at: NOW - 5_000, cwd: "/Users/x/projects/app", transcriptPath: null,
    source: "startup", terminal: { mcTerminalId: TERM, termSessionId: null, termProgram: null } });
  const stale = await until(() => { const r = s.row(); return r && r.canPrompt === false ? r : null; }) as DockAgent;
  const st = s.o().inputStatus!(stale.id);
  assert.notEqual(st?.reason ?? null, null, "stary rekord nie jest gotowy");
  const r = await s.o().deliver(old.id, SID, "Run the tests.") as { ok: boolean; say?: string };
  assert.equal(r.ok, false);
  assert.equal(s.host.ops("type").length, 0, "nic nie wpisane do terminala nowej sesji");
  assert.equal(s.host.ops("submit").length, 0);
  // `codex resume <id>` nazywa swoją sesję: dla tej sesji terminal wraca, dla innej — nie.
  const pt = s.core as unknown as { procTable: ProcTable };
  pt.procTable = new ProcTable({ run: async () => PS.replace(/codex$/, `codex resume ${SID}`) });
  await pt.procTable.refresh();
  assert.equal(s.o().inputStatus!(old.id)?.reason, null, "proces wznowił właśnie tę sesję");
  pt.procTable = new ProcTable({ run: async () => PS.replace(/codex$/, `codex resume ${SID2}`) });
  await pt.procTable.refresh();
  assert.notEqual(s.o().inputStatus!(old.id)?.reason ?? null, null, "proces wznowił inną sesję");
  assert.equal(s.host.ops("type").length, 0);
});

test("Codex: wpisane i Enter, ale bez nowej tury — karta dostaje ok:false i zdanie o braku tury, dziennik zapisuje not-sent", async (t) => {
  const s = await rig(t, { codexConfirmMs: 300 });
  const a = await until(() => { const r = s.row(); return r?.canPrompt === true ? r : null; }) as DockAgent;
  // Bezpośrednio: ta sama funkcja, którą dostaje Glauka.
  const direct = await s.o().deliver(a.id, SID, "Run the tests.") as { ok: boolean; message: string; say?: string };
  assert.equal(direct.ok, false, "brak nowej tury nie jest wysłaniem");
  assert.equal(direct.message, "unconfirmed");
  assert.match(direct.say ?? "", /shows no new turn/);
  assert.equal(s.host.ops("type").length, 1);
  assert.equal(s.host.ops("submit").length, 1, "Enter padł raz");
  // Przez szkic: Send odmówiony z tym samym zdaniem, w dzienniku wysłanych wpis not-sent.
  const s2 = await rig(t, { codexConfirmMs: 300 });
  const a2 = await until(() => { const r = s2.row(); return r?.canPrompt === true ? r : null; }) as DockAgent;
  const { drafts, sent } = draftsOn(s2, a2.id, "Run the tests and tell me which fail.");
  const d = await drafts.draft({ message: "Run the tests there", conversationId: "c_0123456789ab", surface: "widget" });
  assert.equal(d.to?.agentId, a2.id);
  const r = await drafts.send({ draftId: d.id, rev: d.rev });
  assert.equal(r.outcome, "refused");
  assert.equal(r.reason, "not-sent");
  assert.match(r.text, /shows no new turn/);
  const log = await sent.list();
  assert.deepEqual(log.map((e) => [e.outcome, e.reason]), [["refused", "not-sent"]]);
  assert.equal(s2.host.ops("submit").length, 1);
});

test("Codex: odpowiedź Send przy braku nowej tury przychodzi przed limitem aplikacji (10 s), także przy wolnym wpisywaniu", async (t) => {
  // Domyślne okno potwierdzenia i budżet; wpisywanie trwa 3 s, więc samo okno potwierdzenia (liczone od Entera) skończyłoby
  // się dopiero po 10 s — odpowiedź przed limitem daje tylko wspólny budżet wpisywania i czekania.
  const CLIENT_LIMIT_MS = 10_000;
  assert.ok(CODEX_SEND_BUDGET_MS + 1_000 <= CLIENT_LIMIT_MS, `budżet ${CODEX_SEND_BUDGET_MS} ms z zapasem w limicie aplikacji`);
  const s = await rig(t);
  const a = await until(() => { const r = s.row(); return r?.canPrompt === true ? r : null; }) as DockAgent;
  const type = s.host.typeText.bind(s.host);
  s.host.typeText = async (req) => { await new Promise((res) => setTimeout(res, 3_000)); return type(req); };
  const { drafts, sent } = draftsOn(s, a.id, "Run the tests.");
  const d = await drafts.draft({ message: "Run the tests there", conversationId: "c_0123456789ab", surface: "widget" });
  const started = Date.now();
  const r = await drafts.send({ draftId: d.id, rev: d.rev });
  const took = Date.now() - started;
  assert.ok(took < CLIENT_LIMIT_MS - 700, `odpowiedź po ${took} ms`);
  assert.equal(r.outcome, "refused");
  assert.match(r.text, /shows no new turn/);
  assert.deepEqual((await sent.list()).map((e) => e.reason), ["not-sent"]);
});
