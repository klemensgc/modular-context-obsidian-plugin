/** Krok 8: ekran sędziego jest asynchroniczny (host terminali może być osobnym procesem).
 *  Atrapa CLI: skrypt sh, który zapisuje payload ze stdin i oddaje gotowy werdykt. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AgentJudge, type JudgeRequest } from "./judge";

/** Jeden plik atrapy na cały plik testów: macOS skanuje każdy NOWY plik wykonywalny przy pierwszym
 *  uruchomieniu (~3 s, pod obciążeniem >5 s — stąd dawne fałszywe porażki). Katalog payloadów
 *  i opóźnienie przychodzą przez env (execFile dziedziczy process.env w chwili wywołania). */
const BIN_DIR = mkdtempSync(join(tmpdir(), "mc-judge-bin-"));
const BIN = join(BIN_DIR, "claude");
{
  const out = JSON.stringify({ structured_output: { kind: "needs_input", topic: "T", now: "N", question: "Q?", nudge: "" } });
  writeFileSync(BIN, `#!/bin/sh\ncat > "$MC_FAKE_JUDGE_DIR/payload-$$.txt"\n[ -n "$MC_FAKE_JUDGE_SLEEP" ] && sleep "$MC_FAKE_JUDGE_SLEEP"\nprintf '%s' '${out}'\n`);
  chmodSync(BIN, 0o755);
}
function fakeBin(dir: string, sleep = 0): string {
  process.env.MC_FAKE_JUDGE_DIR = dir;
  if (sleep) process.env.MC_FAKE_JUDGE_SLEEP = String(sleep);
  else delete process.env.MC_FAKE_JUDGE_SLEEP;
  return BIN;
}
const payloads = (dir: string) => readdirSync(dir).filter((f) => f.startsWith("payload-")).map((f) => readFileSync(join(dir, f), "utf8"));
const req = (sid: string, screen: JudgeRequest["screen"]): JudgeRequest => ({ sid, sig: "1", cwd: "/nonexistent/cwd", facts: "f", screen, priority: 0 });
async function until(check: () => boolean, ms = 20_000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (check()) return; await new Promise((r) => setTimeout(r, 10)); }
  assert.fail("warunek nie spełniony w czasie");
}

test("judge: asynchroniczny ekran trafia do payloadu w kolejności od najstarszej linii", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-judge-"));
  const judge = new AgentJudge(fakeBin(dir), join(dir, "cache.json"));
  try {
    judge.want(req("s-async-1", async () => ["linia 1", "linia 2", "linia 3"].join("\n")));
    await until(() => judge.get("s-async-1") !== null);
    const [p] = payloads(dir);
    assert.match(p, /TERMINAL SCREEN \(bottom\):\n<<<DATA-[0-9a-f]{18}\nlinia 1\nlinia 2\nlinia 3\nDATA-[0-9a-f]{18}>>>\n/);
    assert.equal(judge.get("s-async-1")?.kind, "needs_input");
  } finally { judge.stop(); }
});

test("judge: odrzucony albo rzucający ekran → (not available), werdykt i tak powstaje", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-judge-"));
  const judge = new AgentJudge(fakeBin(dir), join(dir, "cache.json"));
  try {
    judge.want(req("s-rej-1", () => Promise.reject(new Error("host zniknął"))));
    judge.want(req("s-thr-1", () => { throw new Error("bufor"); }));
    await until(() => judge.get("s-rej-1") !== null && judge.get("s-thr-1") !== null);
    const ps = payloads(dir);
    assert.equal(ps.length, 2);
    for (const p of ps) assert.match(p, /TERMINAL SCREEN \(bottom\):\n<<<DATA-[0-9a-f]{18}\n\(not available\)\nDATA-[0-9a-f]{18}>>>\n/);
  } finally { judge.stop(); }
});

test("judge: licznik współbieżności obejmuje odczyt ekranu (najwyżej 2 naraz)", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mc-judge-"));
  const judge = new AgentJudge(fakeBin(dir, 0.2), join(dir, "cache.json"));
  let release!: () => void;
  const gate = new Promise<string>((r) => { release = () => r("ekran"); });
  try {
    judge.want(req("s-c-1", () => gate));
    judge.want(req("s-c-2", () => gate));
    judge.want(req("s-c-3", () => "od razu"));
    // Dwa sloty zajęte czekaniem na ekran — trzeci czeka w kolejce.
    let st = judge.stats();
    assert.equal(st.running, 2);
    assert.equal(st.queued, 1);
    release();
    let maxRunning = 0;
    await until(() => { st = judge.stats(); maxRunning = Math.max(maxRunning, st.running); return ["s-c-1", "s-c-2", "s-c-3"].every((s) => judge.get(s)); });
    assert.ok(maxRunning <= 2, `running ${maxRunning}`);
    assert.equal(judge.stats().callsLastHour, 3);
  } finally { judge.stop(); }
});
