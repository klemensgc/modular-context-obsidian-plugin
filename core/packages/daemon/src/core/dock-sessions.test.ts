import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DOCK_SESSIONS_MAX, DOCK_SESSIONS_TTL_MS, DockSessionRegistry } from "./dock-sessions";
import { transcriptPath } from "./claude-agents";
import { startDockServer, type DockAgent, type DockResumeResult } from "./dock-server";

const NOW = 1_800_000_000_000;
const SID = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
const CWD = "/Users/x/projects/dock-board";

const agent = (over: Partial<DockAgent> = {}): DockAgent => ({
  id: "p:0:3", sessionId: SID, name: "Dock settings and pets", glyphSvg: "<svg/>", group: "working", kind: "interactive",
  detail: { kind: "doing", text: "Edit main.ts" }, meta: "", certainty: null, ageMs: 1000, elapsedMs: 5000,
  inPlugin: true, active: false, workflows: [], where: "Obsidian · terminal 3/8", verdict: null,
  report: { topic: "Dock settings", now: "editing main.ts", question: "" }, judging: false, empty: false,
  nudge: null, lastNudge: null, cwd: CWD, model: "opus 4.7", lastActive: NOW - 1000,
  closed: false, closedAt: null, resumable: false, ...over,
});

/** A temporary HOME, so the registry's default file and the transcript check land in it. */
function withHome<T>(fn: (home: string) => T | Promise<T>): Promise<T> {
  const home = mkdtempSync(join(process.env.MC_TEST_TMP || tmpdir(), "dock-home-"));
  const prev = process.env.HOME;
  process.env.HOME = home;
  return (async () => {
    try { return await fn(home); }
    finally {
      if (prev === undefined) delete process.env.HOME; else process.env.HOME = prev;
      rmSync(home, { recursive: true, force: true });
    }
  })();
}

const writeTranscript = (cwd: string, sid: string) => {
  const file = transcriptPath(cwd, sid);
  mkdirSync(join(file, ".."), { recursive: true });
  writeFileSync(file, "{}\n");
};

test("registry: live → closed (persisted, resumable) → resumed → live again", () => withHome((home) => {
  const reg = new DockSessionRegistry({ saveDelayMs: 1 });
  assert.equal(reg.file, join(home, ".claude", "mc-dock-sessions.json"));
  reg.observe([agent()], NOW);
  assert.deepEqual(reg.closedRows(NOW), [], "a live session is not a closed row");
  assert.deepEqual(reg.listWith([agent()], NOW, true).map((a) => a.id), ["p:0:3"]);

  // The terminal closes: the session is missing from the next complete snapshot.
  reg.observe([], NOW + 10_000);
  let rows = reg.closedRows(NOW + 20_000);
  assert.equal(rows.length, 1);
  const r = rows[0];
  assert.equal(r.id, `c:${SID}`);
  assert.equal(r.sessionId, SID);
  assert.equal(r.closed, true);
  assert.equal(r.closedAt, NOW + 10_000);
  assert.equal(r.resumable, false, "no transcript on disk yet");
  assert.equal(r.name, "Dock settings and pets");
  assert.equal(r.detail.text, "closed");
  assert.equal(r.group, "idle");
  assert.equal(r.cwd, CWD);
  assert.equal(r.model, "opus 4.7");
  assert.equal(r.where, "Obsidian · terminal 3/8");
  assert.deepEqual(r.report, { topic: "Dock settings", now: "editing main.ts", question: "" });
  assert.equal(r.lastActive, NOW - 1000);
  assert.equal(r.ageMs, 21_000);
  for (const k of ["activity", "errors", "feed", "workflows"] as const) assert.deepEqual(r[k], []);

  // Persisted across a restart (flush = what plugin unload does).
  reg.flush();
  const raw = JSON.parse(readFileSync(reg.file, "utf8"));
  assert.equal(raw.version, 1);
  assert.equal(raw.sessions[SID].closedAt, NOW + 10_000);
  writeTranscript(CWD, SID);
  const again = new DockSessionRegistry({ saveDelayMs: 1 });
  rows = again.closedRows(NOW + 30_000);
  assert.equal(rows.length, 1);
  assert.equal(rows[0].resumable, true, "transcript exists → resumable");

  // Resume: counts as live, then the new terminal row (bound to the same sid) keeps it live.
  again.markResumed(SID, NOW + 40_000);
  assert.deepEqual(again.closedRows(NOW + 40_000), []);
  again.observe([agent({ id: "p:0:9", where: "Obsidian · terminal 9/9" })], NOW + 41_000);
  assert.deepEqual(again.closedRows(NOW + 41_000), []);
  assert.equal(again.get(SID)?.id, "p:0:9");
  again.stop();
}));

test("registry: an incomplete feed never closes sessions; shells and untouched sessions are not remembered", () => withHome(() => {
  const reg = new DockSessionRegistry({ saveDelayMs: 1 });
  reg.observe([agent()], NOW);
  reg.observe([], NOW + 1000, false);
  assert.deepEqual(reg.closedRows(NOW + 2000), [], "the CLI feed was stale: nothing closes");
  reg.observe([agent({ sessionId: "aaaaaaaa-1111", kind: "terminal", id: "p:0:4" }), agent({ sessionId: "bbbbbbbb-2222", empty: true, id: "p:0:5" }),
    agent({ sessionId: null, id: "p:0:6" })], NOW + 3000);
  assert.equal(reg.get("aaaaaaaa-1111"), null);
  assert.equal(reg.get("bbbbbbbb-2222"), null);
  assert.equal(reg.size, 1);
  reg.stop();
}));

test("registry: showClosed off lists only live rows; archive hides a closed row until unarchived", () => withHome(() => {
  const reg = new DockSessionRegistry({ saveDelayMs: 1 });
  reg.observe([agent()], NOW);
  reg.observe([], NOW + 1000);
  const live = [agent({ id: "p:0:1", sessionId: "cccccccc-3333" })];
  assert.deepEqual(reg.listWith(live, NOW + 2000, false).map((a) => a.id), ["p:0:1"]);
  assert.deepEqual(reg.listWith(live, NOW + 2000, true).map((a) => a.id), ["p:0:1", `c:${SID}`]);
  assert.equal(reg.archive(SID), true);
  assert.equal(reg.archive("cccccccc-3333"), false, "not a closed session");
  assert.equal(reg.archivedCount(), 1);
  assert.deepEqual(reg.listWith(live, NOW + 2000, true).map((a) => a.id), ["p:0:1"]);
  assert.equal(reg.unarchive(SID), 1);
  assert.deepEqual(reg.listWith(live, NOW + 2000, true).map((a) => a.id), ["p:0:1", `c:${SID}`]);
  reg.stop();
}));

test("registry: closed sessions expire after 7 days; at most 500 are kept; a broken file starts empty", () => withHome((home) => {
  const reg = new DockSessionRegistry({ saveDelayMs: 1 });
  reg.observe([agent()], NOW);
  reg.observe([], NOW + 1000);
  assert.equal(reg.closedRows(NOW + DOCK_SESSIONS_TTL_MS).length, 1, "still within 7 days");
  reg.observe([], NOW + 1000 + DOCK_SESSIONS_TTL_MS + 1);
  assert.equal(reg.get(SID), null, "dropped after 7 days");

  const many = Array.from({ length: DOCK_SESSIONS_MAX + 20 }, (_, i) =>
    agent({ id: `c:s${String(i).padStart(9, "0")}`, sessionId: `s${String(i).padStart(9, "0")}`, lastActive: NOW + i }));
  reg.observe(many, NOW + 2000);
  assert.equal(reg.size, DOCK_SESSIONS_MAX);
  assert.equal(reg.get("s000000000"), null, "the least recently active go first");
  assert.ok(reg.get(`s${String(DOCK_SESSIONS_MAX + 19).padStart(9, "0")}`));
  reg.stop();

  mkdirSync(join(home, ".claude"), { recursive: true });
  writeFileSync(join(home, ".claude", "mc-dock-sessions.json"), "{ not json");
  assert.equal(new DockSessionRegistry().size, 0);
  writeFileSync(join(home, ".claude", "mc-dock-sessions.json"), JSON.stringify({ sessions: { "../evil": { cwd: "/", firstSeen: 1, lastSeen: 1 }, [SID]: { cwd: "", firstSeen: 1, lastSeen: 1 } } }));
  assert.equal(new DockSessionRegistry().size, 0, "bad ids and records are skipped");
}));

test("HTTP: /api/resume validates the id and maps the hook's 404 / 409 / 200 / 500", async () => {
  const calls: string[] = [];
  const outcomes: Record<string, DockResumeResult | Error> = {
    [`c:${SID}`]: { ok: true, terminal: 3, id: "p:0:12" },
    "c:aaaaaaaa-live": { ok: false, status: 409, error: "This session is still open." },
    "c:bbbbbbbb-gone": { ok: false, status: 404, error: "The session transcript no longer exists." },
    "c:cccccccc-boom": new Error("Could not open a terminal"),
  };
  const server = await startDockServer(0, {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
    resumeAgent: async (id) => {
      calls.push(id);
      const o = outcomes[id];
      if (o instanceof Error) throw o;
      return o ?? { ok: false, status: 404, error: "Unknown session." };
    },
  });
  const base = `http://127.0.0.1:${server.port}`;
  const post = (body: unknown, headers: Record<string, string> = { "Content-Type": "application/json", "X-MC-Dock": "1" }) =>
    fetch(base + "/api/resume", { method: "POST", headers, body: JSON.stringify(body) });
  try {
    let res = await post({ id: `c:${SID}` });
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), { ok: true, terminal: 3, id: "p:0:12" });
    res = await post({ id: "c:aaaaaaaa-live" });
    assert.equal(res.status, 409);
    assert.deepEqual(await res.json(), { ok: false, error: "This session is still open." });
    res = await post({ id: "c:bbbbbbbb-gone" });
    assert.equal(res.status, 404);
    res = await post({ id: "c:cccccccc-boom" });
    assert.equal(res.status, 500);
    assert.deepEqual(await res.json(), { ok: false, error: "Could not open a terminal" });
    assert.equal((await post({ id: "../etc" })).status, 400);
    assert.equal((await post({})).status, 400);
    assert.equal((await post({ id: `c:${SID}` }, { "Content-Type": "application/json" })).status, 403, "needs X-MC-Dock");
    assert.deepEqual(calls, [`c:${SID}`, "c:aaaaaaaa-live", "c:bbbbbbbb-gone", "c:cccccccc-boom"]);
  } finally {
    server.close();
  }
});

test("HTTP: /api/resume without a resume hook is 501; closed rows reach /api/agents unchanged", async () => {
  const closed: DockAgent = { ...agent(), id: `c:${SID}`, closed: true, closedAt: NOW, resumable: true, group: "idle", detail: { kind: "done", text: "closed" } };
  const server = await startDockServer(0, {
    listAgents: () => [agent({ id: "p:0:1", sessionId: "dddddddd-4444" }), closed], focusAgent: () => "gone",
    master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
  });
  const base = `http://127.0.0.1:${server.port}`;
  try {
    const res = await fetch(base + "/api/resume", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify({ id: `c:${SID}` }) });
    assert.equal(res.status, 501);
    const data = await (await fetch(base + "/api/agents")).json();
    const rows = data.agents.map((a: any) => [a.id, a.closed, a.closedAt, a.resumable]);
    assert.deepEqual(rows, [["p:0:1", false, null, false], [`c:${SID}`, true, NOW, true]]);
  } finally {
    server.close();
  }
});

// A closed row recorded with a path for a name shows its topic instead.
test("closed rows: a path or a temporary folder's name recorded earlier gives way to the topic or the fallback", () => withHome(() => {
  const reg = new DockSessionRegistry({ saveDelayMs: 1 });
  const tmp = "/private/var/folders/ab/demo/T/mc-dock-mars-Ab12Cd";
  const sid2 = "1f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
  reg.observe([agent({ name: "var/folders/ab/demo/T/screenshot.png" }), agent({ id: "c:" + sid2, sessionId: sid2, name: "mc-dock-mars-ab12cd-89", cwd: tmp, report: null })], NOW);
  reg.observe([], NOW + 10_000);
  const rows = reg.closedRows(NOW + 20_000);
  assert.deepEqual(rows.map((r) => r.name).sort(), ["Dock settings", "New session"]);
}));
