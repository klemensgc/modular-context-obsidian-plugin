import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { SessionStore } from "./session-store";
import type { AgentEvent } from "./state";

const SID = "11111111-2222-3333-4444-555555555555";
const T0 = Date.now();
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
const start = (at = T0): AgentEvent => ({ kind: "session.start", sid: SID, agent: "claude", at, cwd: "/w", source: "startup" });
const prompt = (at: number): AgentEvent => ({ kind: "prompt", sid: SID, agent: "claude", at });
const requested = (at: number, requestId: string): AgentEvent =>
  ({ kind: "decision.requested", sid: SID, agent: "claude", at, requestId, toolName: "Bash", toolUseId: null });

async function tempDir(t: { after(fn: () => Promise<void> | void): void }) {
  const dir = await mkdtemp(join(tmpdir(), "mc-session-store-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  return dir;
}

test("dispatch: onChange tylko przy wzroście rev; superseded zwracane z wywołania", () => {
  const store = new SessionStore();
  const seen: number[] = [];
  const off = store.onChange((s) => seen.push(s.rev));
  assert.deepEqual(store.dispatch(start()), { changed: true, superseded: [] });
  // To samo zdarzenie drugi raz nic nie zmienia.
  assert.equal(store.dispatch(start()).changed, false);
  store.dispatch(prompt(T0 + 1));
  store.dispatch(requested(T0 + 2, "req-1"));
  const r = store.dispatch(prompt(T0 + 3));
  assert.deepEqual(r, { changed: true, superseded: ["req-1"] });
  // Zdarzenie bez zmiany po wyparciu nie powtarza superseded.
  assert.deepEqual(store.dispatch({ kind: "decision.passthrough", sid: SID, agent: "claude", at: T0 + 4, requestId: "req-1" }),
    { changed: false, superseded: [] });
  assert.equal(seen.length, 4);
  assert.deepEqual(seen, [1, 2, 3, 4]);
  off();
  store.dispatch(prompt(T0 + 10));
  assert.equal(seen.length, 4, "po wypisaniu brak powiadomień");
  assert.equal(store.state.sessions[SID].phase, "working");
});

test("persist: jeden zapis po debounce, atomowo, bez pending i bez plików tymczasowych", async (t) => {
  const dir = await tempDir(t);
  const path = join(dir, "nested", "sessions.json");
  const store = new SessionStore({ persistPath: path, persistDelayMs: 40, log: () => assert.fail("brak błędów") });
  store.dispatch(start());
  store.dispatch(prompt(T0 + 1));
  store.dispatch(requested(T0 + 2, "req-1"));
  await sleep(10);
  await assert.rejects(readFile(path, "utf8"), "przed debounce brak pliku");
  await sleep(80);
  const saved = JSON.parse(await readFile(path, "utf8"));
  assert.equal(saved.sessions.length, 1);
  assert.equal(saved.sessions[0].phase, "blocked");
  assert.equal("pending" in saved.sessions[0], false);
  assert.deepEqual((await readdir(join(dir, "nested"))).filter((f) => f.endsWith(".tmp")), []);
  // close() dopisuje zaległą zmianę bez czekania na debounce.
  store.dispatch(prompt(T0 + 5));
  await store.close();
  assert.equal(JSON.parse(await readFile(path, "utf8")).sessions[0].phase, "working");
});

test("load: przywraca sesje bez pending; brak pliku = pusto bez logu; uszkodzony/nieczytelny = pusto + klasa błędu", async (t) => {
  const dir = await tempDir(t);
  const path = join(dir, "sessions.json");
  const first = new SessionStore({ persistPath: path, persistDelayMs: 0 });
  first.dispatch(start());
  first.dispatch(prompt(T0 + 1));
  first.dispatch(requested(T0 + 2, "req-1"));
  await first.close();

  const second = new SessionStore({ persistPath: path });
  let notified = 0;
  second.onChange(() => notified++);
  await second.load();
  const rec = second.state.sessions[SID];
  assert.ok(rec);
  assert.deepEqual(rec.pending, []);
  assert.equal(rec.phaseSrc, "restored");
  assert.equal(rec.phase, "waiting", "blocked bez pending wraca jako waiting");
  assert.ok(second.state.rev > first.state.rev, "rev monotoniczny przez restart");
  assert.equal(notified, 1);

  const logs: string[] = [];
  const missing = new SessionStore({ persistPath: join(dir, "brak.json"), log: (m) => logs.push(m) });
  await missing.load();
  assert.deepEqual(missing.state.sessions, {});
  assert.equal(logs.length, 0, "brak pliku to nie błąd");

  await writeFile(path, "{ to nie json");
  const broken = new SessionStore({ persistPath: path, log: (m) => logs.push(m) });
  await broken.load();
  assert.deepEqual(broken.state.sessions, {});
  assert.equal(logs.length, 1);
  assert.match(logs[0], /SyntaxError/);
  assert.doesNotMatch(logs[0], /to nie json/, "treść migawki nie trafia do logu");

  const dirAsFile = new SessionStore({ persistPath: dir, log: (m) => logs.push(m) });
  await dirAsFile.load();
  assert.deepEqual(dirAsFile.state.sessions, {});
  assert.equal(logs.length, 2);
  assert.match(logs[1], /EISDIR/);
});

test("load po zdarzeniach dokłada tylko nieznane sesje", async (t) => {
  const dir = await tempDir(t);
  const path = join(dir, "sessions.json");
  const OTHER = "99999999-2222-3333-4444-555555555555";
  const first = new SessionStore({ persistPath: path, persistDelayMs: 0 });
  first.dispatch(start());
  first.dispatch({ kind: "session.start", sid: OTHER, agent: "codex", at: T0, cwd: "/x", source: "startup" });
  await first.close();
  const second = new SessionStore({ persistPath: path });
  second.dispatch(prompt(T0 + 50));
  await second.load();
  assert.equal(second.state.sessions[SID].phase, "working", "żywa sesja nie jest nadpisana migawką");
  assert.equal(second.state.sessions[OTHER].agent, "codex");
});

test("persist: po błędzie zapisu migawka czeka na dysk — nowe zdarzenia nie wymuszają zapisu, ponowienie po odstępie, ostatnia próba przy close()", async (t) => {
  const { chmod, mkdir } = await import("node:fs/promises");
  const root = await mkdtemp(join(tmpdir(), "mo-session-retry-"));
  t.after(async () => { for (const d of ["a", "b"]) await chmod(join(root, d), 0o700).catch(() => undefined); await rm(root, { recursive: true, force: true }); });
  const failed = (logs: string[]) => logs.filter((m) => m.includes("zapis migawki nieudany")).length;
  // a: długi odstęp ponowienia — zdarzenia w oknie nie dają kolejnych prób; close() zapisuje.
  const a = join(root, "a");
  await mkdir(a, { mode: 0o700 });
  const logsA: string[] = [];
  const sa = new SessionStore({ persistPath: join(a, "sessions.json"), persistDelayMs: 5, retryDelaysMs: [60_000], log: (m) => logsA.push(m) });
  await chmod(a, 0o500);
  sa.dispatch(start());
  await sleep(40);
  assert.equal(failed(logsA), 1, JSON.stringify(logsA));
  assert.deepEqual(sa.saveStatus(), { saveErrors: 1, pending: true });
  for (let i = 1; i <= 5; i++) { sa.dispatch(prompt(T0 + i * 1000)); await sleep(10); }
  assert.equal(failed(logsA), 1, "bez zapisu przy każdym zdarzeniu");
  await chmod(a, 0o700);
  await sa.close();
  const saved = JSON.parse(await readFile(join(a, "sessions.json"), "utf8"));
  assert.deepEqual([saved.sessions.length, saved.sessions[0].sid, saved.sessions[0].phase], [1, SID, "working"], "migawka po close() z ostatnią zmianą");
  assert.deepEqual(sa.saveStatus(), { saveErrors: 1, pending: false });
  // b: krótki odstęp — ponowienie samo zapisuje, gdy katalog wróci.
  const b = join(root, "b");
  await mkdir(b, { mode: 0o700 });
  const logsB: string[] = [];
  const sb = new SessionStore({ persistPath: join(b, "sessions.json"), persistDelayMs: 5, retryDelaysMs: [40], log: (m) => logsB.push(m) });
  await chmod(b, 0o500);
  sb.dispatch(start());
  await sleep(20);
  await chmod(b, 0o700);
  await sleep(150);
  assert.ok((await readdir(b)).includes("sessions.json"), "ponowienie bez nowego zdarzenia: " + JSON.stringify(logsB));
  await sb.close();
});

test("persist: close() bez nowego zdarzenia po nieudanym zapisie zapisuje migawkę", async (t) => {
  const { chmod, mkdir } = await import("node:fs/promises");
  const root = await mkdtemp(join(tmpdir(), "mo-session-close-"));
  const dir = join(root, "d");
  t.after(async () => { await chmod(dir, 0o700).catch(() => undefined); await rm(root, { recursive: true, force: true }); });
  await mkdir(dir, { mode: 0o700 });
  const file = join(dir, "sessions.json");
  const logs: string[] = [];
  const store = new SessionStore({ persistPath: file, persistDelayMs: 10, log: (m) => logs.push(m) });
  await chmod(dir, 0o500);
  store.dispatch(start());
  await sleep(60);
  assert.ok(logs.some((m) => m.includes("zapis migawki nieudany")), JSON.stringify(logs));
  await chmod(dir, 0o700);
  await store.close();
  assert.ok((await readdir(dir)).includes("sessions.json"));
});
