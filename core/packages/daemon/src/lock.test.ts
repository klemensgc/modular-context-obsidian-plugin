/** Krok 9: lock jednej instancji dockd. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawn } from "node:child_process";
import { acquireLock, isDockdPsLine, liveDockdLock, parseEtime, psIsDockd, readLock, releaseLock, TAKEOVER_STALE_MS, type LockInfo } from "./lock";
import { existsSync, utimesSync } from "node:fs";

const info = (instanceId: string, pid = process.pid): LockInfo => ({ pid, startedAt: 1, instanceId, port: 47999, version: "t" });
const file = async () => join(await mkdtemp(join(tmpdir(), "mc-lock-")), "dockd.lock");

test("świeży lock → ok, plik z pid/instanceId", async () => {
  const f = await file();
  const r = await acquireLock(f, info("a1"));
  assert.equal(r.ok, true);
  assert.deepEqual(await readLock(f), info("a1"));
});

test("zajęty przez żywy dockd → busy (holder); żywy pid, ale nie dockd → przejęcie", async () => {
  const f = await file();
  await writeFile(f, JSON.stringify(info("other", 4242)));
  const busy = await acquireLock(f, info("me"), { isAlive: () => true, isDockd: async () => true });
  assert.equal(busy.ok, false);
  assert.equal(!busy.ok && busy.holder?.pid, 4242);
  const taken = await acquireLock(f, info("me"), { isAlive: () => true, isDockd: async () => false });
  assert.equal(taken.ok, true);
  assert.equal((await readLock(f))?.instanceId, "me");
});

test("martwy pid albo uszkodzony plik → przejęcie", async () => {
  const f = await file();
  await writeFile(f, JSON.stringify(info("dead", 999_999)));
  assert.equal((await acquireLock(f, info("me"), { isAlive: () => false, isDockd: async () => true })).ok, true);
  await writeFile(f, "{zepsuty");
  assert.equal((await acquireLock(f, info("me2"))).ok, true);
  assert.equal((await readLock(f))?.instanceId, "me2");
});

test("release tylko własnego; liveDockdLock", async () => {
  const f = await file();
  await acquireLock(f, info("mine"));
  assert.equal(await releaseLock(f, "someone-else"), false);
  assert.ok(await readFile(f, "utf8"));
  assert.equal((await liveDockdLock(f, { isAlive: () => true, isDockd: async () => true }))?.instanceId, "mine");
  assert.equal(await liveDockdLock(f, { isAlive: () => true, isDockd: async () => false }), null);
  assert.equal(await releaseLock(f, "mine"), true);
  assert.equal(await readLock(f), null);
  assert.equal(await liveDockdLock(f), null);
});

test("regresja review: przejęcie pod plikiem przejęcia — świeży plik przejęcia blokuje, osierocony jest sprzątany", async () => {
  const f = await file();
  await writeFile(f, JSON.stringify(info("dead", 999_999)));
  // Ktoś właśnie przejmuje (świeży .takeover): nie kasujemy cudzego locka, po próbach → busy.
  await writeFile(`${f}.takeover`, "x");
  const busy = await acquireLock(f, info("me"), { isAlive: () => false, sleep: async () => undefined });
  assert.equal(busy.ok, false);
  assert.equal((await readLock(f))?.instanceId, "dead", "lock nietknięty");
  // Osierocony plik przejęcia (kandydat padł): po TAKEOVER_STALE_MS sprzątnięty, przejęcie się udaje.
  const old = (Date.now() - TAKEOVER_STALE_MS - 1000) / 1000;
  utimesSync(`${f}.takeover`, old, old);
  const ok = await acquireLock(f, info("me"), { isAlive: () => false, sleep: async () => undefined });
  assert.equal(ok.ok, true);
  assert.equal((await readLock(f))?.instanceId, "me");
  assert.equal(existsSync(`${f}.takeover`), false, "plik przejęcia zwolniony");
});

test("regresja review: holder = dockd tylko przy argv „dockd.cjs run” i starcie procesu nie później niż lock", async () => {
  assert.equal(parseEtime("05:07"), 307_000);
  assert.equal(parseEtime("01:00:00"), 3_600_000);
  assert.equal(parseEtime("2-00:00:01"), 172_801_000);
  assert.equal(parseEtime("x"), null);
  const now = 1_000_000_000;
  const lockAt = now - 60_000; // lock zapisany minutę temu
  assert.equal(isDockdPsLine("01:01 /opt/homebrew/bin/node /Users/x/.modular-context/dock/daemon/dockd.cjs run", lockAt, now), true, "proces sprzed locka");
  assert.equal(isDockdPsLine("00:30 /opt/homebrew/bin/node /x/dockd.cjs run", lockAt, now), false, "pid z recyklingu: start po zapisie locka");
  assert.equal(isDockdPsLine("01:01 tail -f /Users/x/Library/Logs/modular-context/dockd.log", lockAt, now), false);
  assert.equal(isDockdPsLine("01:01 /opt/homebrew/bin/node /x/dockd.cjs status", lockAt, now), false);
  assert.equal(isDockdPsLine("01:01 vim /x/dockd.lock", lockAt, now), false);
  assert.equal(isDockdPsLine("00:01 node /x/dockd.cjs run", 0, now), true, "lock bez startedAt: samo argv");
  // Prawdziwy proces: argv z „dockd.cjs run”, start po/przed lockiem.
  const before = Date.now();
  const c = spawn(process.execPath, ["-e", "setTimeout(() => {}, 5000)", "/tmp/dockd.cjs", "run"], { stdio: "ignore" });
  try {
    await new Promise((r) => setTimeout(r, 200));
    assert.equal(await psIsDockd(c.pid!, before + 500), true, "lock zapisany tuż po starcie procesu");
    assert.equal(await psIsDockd(c.pid!, before - 120_000), false, "lock sprzed 2 min → pid z recyklingu");
  } finally { c.kill("SIGKILL"); }
  const tail = spawn(process.execPath, ["-e", "setTimeout(() => {}, 5000)", "/x/Logs/dockd.log"], { stdio: "ignore" });
  try {
    await new Promise((r) => setTimeout(r, 100));
    assert.equal(await psIsDockd(tail.pid!, Date.now()), false);
  } finally { tail.kill("SIGKILL"); }
});

test("wyścig okna zapisu: konkurent między zapisem treści a publikacją nie widzi pustego locka → dokładnie jeden właściciel", async () => {
  // Dawniej open(wx) + writeFile: w tym oknie plik istniał pusty, konkurent brał go za uszkodzony
  // (martwy) lock, przejmował go i OBAJ dostawali ok:true. Teraz plik pojawia się z pełną treścią.
  for (const dead of [false, true]) {
    const f = await file();
    if (dead) await writeFile(f, JSON.stringify(info("dead", 999_999)));
    const alive = new Set([5001, 5002]);
    const base = { isAlive: (pid: number) => alive.has(pid), isDockd: async (pid: number) => alive.has(pid), sleep: async () => undefined };
    let fired = false;
    let seen: string | null | undefined;
    let inner: Awaited<ReturnType<typeof acquireLock>> | null = null;
    const outer = await acquireLock(f, info("A", 5001), {
      ...base,
      beforePublish: async (p) => {
        if (fired) return;
        fired = true;
        seen = await readFile(p, "utf8").catch(() => null);
        inner = await acquireLock(f, info("B", 5002), base);
      },
    });
    assert.equal(fired, true);
    assert.notEqual(seen, "", "plik locka nigdy nie jest widoczny pusty");
    const results = [outer, inner!];
    assert.equal(results.filter((r) => r.ok).length, 1, `dead=${dead}: ${JSON.stringify(results)}`);
    const winner = results.find((r) => r.ok)!;
    assert.equal((await readLock(f))?.instanceId, winner.ok ? winner.info.instanceId : null);
    // Żadnych plików tymczasowych po publikacji.
    const { readdir } = await import("node:fs/promises");
    const { dirname } = await import("node:path");
    assert.deepEqual((await readdir(dirname(f))).filter((n) => n.endsWith(".tmp")), []);
  }
});
