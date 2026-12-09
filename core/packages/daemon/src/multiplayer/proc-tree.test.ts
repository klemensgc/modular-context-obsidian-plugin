/** Multiplayer: stopping a process tree is reported only when it is known (line Z-46). A tree is a shell with a child
 *  in its own session and a plain child, like a command of a model; `ps` is the real one or a stand-in that fails or
 *  cuts its output. Every process here sleeps at most 20 s and is killed at the end of its test. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { alive, processTable, psAt, runPs, sameProcess, startTimeOf, stopTree, type PsRun } from "./proc-tree";

interface Tree { root: number; setsid: number; plain: number; done(): void }

/** sh → (perl setsid sleep 20) & sleep 20, started as its own group like a task. */
async function tree(): Promise<Tree> {
  const dir = mkdtempSync(join(tmpdir(), "mp-tree-"));
  const file = join(dir, "pids");
  const sh = spawn("/bin/sh", ["-c", `/usr/bin/perl -e 'use POSIX (); POSIX::setsid(); exec "/bin/sleep", "20"' & echo $! > "${file}"; /bin/sleep 20 & echo $! >> "${file}"; wait`],
    { detached: true, stdio: "ignore" });
  const end = Date.now() + 5000;
  let pids: number[] = [];
  while (Date.now() < end) {
    try { pids = readFileSync(file, "utf8").trim().split("\n").map(Number).filter((n) => n > 0); } catch { /* not yet */ }
    if (pids.length === 2) break;
    await new Promise((r) => setTimeout(r, 20));
  }
  assert.equal(pids.length, 2, "the tree started");
  // The setsid child needs a moment to leave the group.
  await new Promise((r) => setTimeout(r, 150));
  return { root: sh.pid!, setsid: pids[0], plain: pids[1], done: () => {
    for (const p of [sh.pid!, ...pids]) { try { process.kill(p, "SIGKILL"); } catch { /* gone */ } }
    rmSync(dir, { recursive: true, force: true });
  } };
}

const opts = (ps?: PsRun) => ({ graceMs: 300, verifyMs: 1000, ...(ps ? { ps } : {}) });

test("Z-46: with the real ps every process of the tree is gone and the stop is confirmed", async () => {
  const t = await tree();
  try {
    assert.equal(await stopTree(t.root, opts()), true);
    for (const p of [t.root, t.setsid, t.plain]) assert.equal(alive(p), false, `${p} gone`);
  } finally { t.done(); }
});

test("Z-46: ps that fails is never a confirmed stop; the root and its group are still ended", async () => {
  const t = await tree();
  try {
    const failing: PsRun = async () => { throw new Error("ps failed"); };
    assert.equal(await stopTree(t.root, opts(failing)), false, "not confirmed without a table");
    assert.equal(alive(t.root), false, "the root was ended");
    assert.equal(alive(t.plain), false, "its group was ended");
    assert.equal(alive(t.setsid), true, "the child in its own session could not be found: that is why it is not confirmed");
  } finally { t.done(); }
});

test("Z-46: a cut or partial table is not a table: a line cut in the middle, no row of the root, no row of this service", async () => {
  const full = await runPs(["-A", "-o", "pid=,ppid=,pgid="]);
  const variants: [string, (root: number) => string][] = [
    ["cut in the middle of a line", () => full.slice(0, Math.floor(full.length / 2)).replace(/\n?[^\n]*$/, "\n 12"),],
    ["without the root", (root) => full.split("\n").filter((l) => !new RegExp(`^\\s*${root}\\s`).test(l)).join("\n")],
    ["without this service", () => full.split("\n").filter((l) => !new RegExp(`^\\s*${process.pid}\\s`).test(l)).join("\n")],
  ];
  for (const [label, cut] of variants) {
    const t = await tree();
    try {
      const ps: PsRun = async (args) => (args.includes("-A") ? cut(t.root) : runPs(args));
      assert.equal(await stopTree(t.root, opts(ps)), false, label);
    } finally { t.done(); }
  }
  await assert.rejects(processTable(async () => "  1 0 1\n  2 1 2\n"), /incomplete/, "a table without this service throws");
  await assert.rejects(processTable(async () => `${process.pid} 1 ${process.pid}\n 77 1\n`), /unreadable/, "a cut line throws");
});

test("Z-46: a root already gone cannot show its tree: not confirmed", async () => {
  const sh = spawn("/bin/sh", ["-c", "exit 0"], { stdio: "ignore" });
  await new Promise((r) => sh.once("exit", r));
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(await stopTree(sh.pid!, opts()), false);
});

test("sameProcess: gone, a stranger, and a live process ps cannot tell apart (unknown) are kept apart", async () => {
  const p = spawn("/bin/sleep", ["20"], { stdio: "ignore" });
  try {
    const started = (await startTimeOf(p.pid!))!;
    assert.ok(started);
    assert.equal(await sameProcess(p.pid!, started, "/bin/sleep"), "other", "no `exec` in its command line: not a task");
    assert.equal(await sameProcess(p.pid!, started, "sleep", async () => { throw new Error("ps failed"); }), "unknown");
    assert.equal(await sameProcess(p.pid!, "", "sleep"), "unknown", "no start time recorded");
    assert.equal(await sameProcess(p.pid!, started, "sleep", async () => "garbage"), "unknown");
    p.kill("SIGKILL");
    await new Promise((r) => p.once("exit", r));
    assert.equal(await sameProcess(p.pid!, started, "sleep"), "gone");
  } finally { try { p.kill("SIGKILL"); } catch { /* gone */ } }
});

test("ps that prints a whole-looking table and then fails is a failure, not a table", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mp-ps-"));
  try {
    const bin = join(dir, "ps");
    // Every row the checks look for is there; only the exit status says the output may be cut.
    writeFileSync(bin, `#!/bin/sh\nprintf '%s\\n' "${process.pid} 1 ${process.pid}" "${process.ppid} 1 ${process.ppid}"\nexit 1\n`);
    chmodSync(bin, 0o755);
    await assert.rejects(psAt(bin)(["-A", "-o", "pid=,ppid=,pgid="]));
    await assert.rejects(processTable(psAt(bin)));
    const t = await tree();
    try { assert.equal(await stopTree(t.root, opts(psAt(bin))), false); } finally { t.done(); }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a child born after the first table and a grandchild it starts in a new session on TERM: both are ended before the stop is confirmed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "mp-tree-late-"));
  const cFile = join(dir, "c"), gFile = join(dir, "g");
  // C ignores TERM; on TERM it starts G in a new session (sleep 20) and records its id.
  const c = `use POSIX (); $SIG{TERM} = sub { my $p = fork(); if (!$p) { POSIX::setsid(); exec "/bin/sleep", "20" } open(my $f, ">", "${gFile}"); print $f $p; close $f; }; open(my $f, ">", "${cFile}"); print $f $$; close $f; sleep 1 for 1..20;`;
  // The root starts C on USR1.
  const root = spawn("/usr/bin/perl", ["-e", `$SIG{USR1} = sub { if (!fork()) { exec "/usr/bin/perl", "-e", q{${c}} } }; sleep 1 for 1..20;`], { detached: true, stdio: "ignore" });
  await new Promise((r) => setTimeout(r, 200));
  let calls = 0;
  // The real ps; C is born right after the first table was taken (a table is always a moment old).
  const ps: PsRun = async (args) => {
    const out = await runPs(args);
    if (++calls === 1) {
      process.kill(root.pid!, "SIGUSR1");
      const end = Date.now() + 3000;
      while (!existsSync(cFile) && Date.now() < end) await new Promise((r) => setTimeout(r, 10));
      await new Promise((r) => setTimeout(r, 50));
    }
    return out;
  };
  let g = 0, cPid = 0;
  try {
    const confirmed = await stopTree(root.pid!, { graceMs: 400, verifyMs: 1000, ps });
    cPid = Number(readFileSync(cFile, "utf8"));
    try { g = Number(readFileSync(gFile, "utf8")); } catch { /* no G */ }
    assert.ok(g > 0, "C started G on TERM");
    assert.equal(alive(root.pid!), false, "root gone");
    assert.equal(alive(cPid), false, "C gone");
    assert.equal(alive(g), false, "G gone");
    assert.equal(confirmed, true, "every process of the tree ended");
  } finally {
    for (const p of [root.pid!, cPid, g]) { if (p > 1) { try { process.kill(p, "SIGKILL"); } catch { /* gone */ } } }
    rmSync(dir, { recursive: true, force: true });
  }
});

test("a tree that never reaches a fixed point (every table shows a new process) is never a confirmed stop", async () => {
  const t = await tree();
  let n = 0;
  // A stand-in table: the real one plus a fresh child of the root each time (ids that do not exist).
  const ps: PsRun = async (args) => { const out = await runPs(args); n++; return `${out}${900000 + n} ${t.root} ${t.root}\n`; };
  try {
    assert.equal(await stopTree(t.root, opts(ps)), false, "no fixed point: not confirmed");
    assert.equal(alive(t.root), false, "the root still ended");
  } finally { t.done(); }
});
