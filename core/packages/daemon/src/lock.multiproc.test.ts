/** Regresja review kroku 9: przejęcie martwego locka przez kilka procesów naraz daje DOKŁADNIE
 *  jednego właściciela. Ten plik (bundel cjs) uruchamia sam siebie jako dzieci (MC_LOCK_CHILD):
 *  każde dziecko czeka na wspólny moment startu, woła acquireLock na locku z martwym pid 999999,
 *  drukuje wynik i trzyma lock jeszcze chwilę (żeby rodzeństwo widziało żywego holdera). */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { acquireLock, pidAlive, readLock } from "./lock";

const CHILD = process.env.MC_LOCK_CHILD;

async function child(lockPath: string): Promise<void> {
  const start = Number(process.env.MC_LOCK_START);
  while (Date.now() < start) await new Promise((r) => setTimeout(r, 2));
  const id = `c${process.pid}`;
  // isDockd: każdy żywy pid traktujemy jak dockd (dzieci to nie „dockd.cjs run").
  const r = await acquireLock(lockPath, { pid: process.pid, startedAt: Date.now(), instanceId: id, port: 1, version: "t" },
    { isDockd: async (pid) => pidAlive(pid) });
  process.stdout.write(JSON.stringify({ ok: r.ok, id }) + "\n");
  await new Promise((r) => setTimeout(r, 300));
}

function runChild(lockPath: string, start: number): Promise<{ ok: boolean; id: string }> {
  const env: Record<string, string | undefined> = { ...process.env, MC_LOCK_CHILD: lockPath, MC_LOCK_START: String(start) };
  delete env.NODE_TEST_CONTEXT;
  return new Promise((resolve, reject) => {
    const c = spawn(process.execPath, [__filename], { env, stdio: ["ignore", "pipe", "inherit"] });
    let out = "";
    c.stdout.on("data", (b: Buffer) => { out += b.toString("utf8"); });
    c.on("error", reject);
    c.on("exit", (code) => {
      try { resolve(JSON.parse(out.trim().split("\n")[0])); }
      catch { reject(new Error(`dziecko bez wyniku (exit ${code})`)); }
    });
  });
}

if (CHILD) {
  void child(CHILD).then(() => process.exit(0), () => process.exit(3));
} else {
  test("regresja review: martwy lock + 4 równoległe procesy → dokładnie jeden właściciel (10 rund)", { timeout: 60_000 }, async () => {
    for (let round = 0; round < 10; round++) {
      const dir = mkdtempSync(join(tmpdir(), "mc-lockmp-"));
      const lockPath = join(dir, "dockd.lock");
      writeFileSync(lockPath, JSON.stringify({ pid: 999_999, startedAt: 1, instanceId: "dead", port: 1, version: "t" }));
      const start = Date.now() + 400;
      const results = await Promise.all(Array.from({ length: 4 }, () => runChild(lockPath, start)));
      const owners = results.filter((r) => r.ok);
      assert.equal(owners.length, 1, `runda ${round}: właściciele ${JSON.stringify(results)}`);
      assert.equal((await readLock(lockPath))?.instanceId, owners[0].id, `runda ${round}: plik locka należy do zwycięzcy`);
    }
  });
}
