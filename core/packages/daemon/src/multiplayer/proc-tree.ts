/** Multiplayer, recipient side: stopping a process together with everything it started, and telling for sure that
 *  nothing is left.
 *
 *  A command an agent runs may live in its own session and process group, so a signal to the agent's process (or to
 *  its group) does not reach it. A stop therefore takes a snapshot of every descendant by parent id and freezes the
 *  tree (SIGSTOP) until a fresh snapshot adds nothing (a fixed point: a frozen process starts nothing). Then it sends
 *  TERM to each (and to the group of each group leader, the root's own group always) and lets them run (SIGCONT).
 *  During the grace period the table is read again, so a process started by one of them (also in a new session) joins
 *  the tree. Whatever lives after the grace period is frozen to a fixed point again and gets KILL, and the stop says
 *  "stopped" only when every recorded id and group answers ESRCH.
 *
 *  Fail-closed: a snapshot counts only when `ps` gave the whole table (no error, every line readable, this service's
 *  own process in it) and the table shows the root while it lives. Without a first snapshot, without a fixed point
 *  (a table failed, or new processes kept coming), or with a root that was already gone (its children cannot be
 *  found any more), the stop still signals everything it knows, but it is never reported as confirmed. A process
 *  that one of them starts in a new session on TERM and leaves before the next table is read can still go unseen. */
import { execFile } from "node:child_process";

export interface ProcRow { pid: number; ppid: number; pgid: number }

export type PsRun = (args: string[]) => Promise<string>;

/** `ps` at `bin`, without a shell; any error (exit status, timeout, an output over the buffer) rejects, whatever it
 *  printed before: a part of a table is never read as the table. */
export const psAt = (bin: string): PsRun => (args) => new Promise((resolve, reject) => {
  execFile(bin, args, { timeout: 5000, maxBuffer: 4 * 1024 * 1024, env: { LC_ALL: "C", PATH: "/usr/bin:/bin" } }, (err, out) => {
    if (err) reject(err); else resolve(String(out ?? ""));
  });
});
export const runPs: PsRun = psAt("/bin/ps");

/** Every process of this Mac with its parent and group (one `ps`). A table that is not whole throws: a line that is
 *  not three numbers, or no row of this service's own process. */
export async function processTable(ps: PsRun = runPs): Promise<ProcRow[]> {
  const out = await ps(["-A", "-o", "pid=,ppid=,pgid="]);
  const rows: ProcRow[] = [];
  for (const line of out.split("\n")) {
    if (!line.trim()) continue;
    const m = /^\s*(\d+)\s+(\d+)\s+(\d+)\s*$/.exec(line);
    if (!m) throw new Error("ps: unreadable line");
    rows.push({ pid: Number(m[1]), ppid: Number(m[2]), pgid: Number(m[3]) });
  }
  if (!rows.some((r) => r.pid === process.pid)) throw new Error("ps: incomplete table");
  return rows;
}

/** The root and all its descendants by parent id (the root is listed even when the table does not show it). */
export function descendants(rows: ProcRow[], root: number): number[] {
  return descendantsOf(rows, [root]);
}

/** The given processes and all their descendants by parent id. */
export function descendantsOf(rows: ProcRow[], roots: Iterable<number>): number[] {
  const kids = new Map<number, number[]>();
  for (const r of rows) { const l = kids.get(r.ppid) ?? []; l.push(r.pid); kids.set(r.ppid, l); }
  const out: number[] = [...new Set(roots)];
  const has = new Set(out);
  for (let i = 0; i < out.length; i++) for (const k of kids.get(out[i]) ?? []) if (!has.has(k) && k > 1) { has.add(k); out.push(k); }
  return out;
}

/** The process exists (ESRCH = gone; EPERM still means it exists). */
export function alive(pid: number): boolean {
  try { process.kill(pid, 0); return true; } catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
}

/** Some process of the group still exists (ESRCH = none; EPERM still means one exists). */
export function groupAlive(pgid: number): boolean {
  if (!Number.isSafeInteger(pgid) || pgid <= 1) return false;
  try { process.kill(-pgid, 0); return true; } catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
}

function signal(pid: number, sig: NodeJS.Signals): void {
  try { process.kill(pid, sig); } catch { /* gone */ }
}

const pause = (ms: number) => new Promise<void>((r) => { const t = setTimeout(r, ms); t.unref?.(); });

/** A snapshot that can be trusted: the whole table, showing the root while it lives; null otherwise. */
async function snapshot(ps: PsRun, root: number): Promise<ProcRow[] | null> {
  let rows: ProcRow[];
  try { rows = await processTable(ps); } catch { return null; }
  if (!rows.some((r) => r.pid === root) && alive(root)) return null;
  return rows;
}

export interface StopTreeOptions { graceMs: number; verifyMs: number; ps?: PsRun }

/** Snapshots a stop takes at most to reach a fixed point of the frozen tree. */
const FREEZE_ROUNDS = 8;
/** How often the table is read again during the grace period (ms). */
const GRACE_READ_MS = 100;

/** Freezes `seen` and every descendant a fresh table shows under it, until a table adds nothing. Group leaders among
 *  them join `groups`. false = no fixed point: a table could not be read, or new processes kept coming. */
async function freeze(ps: PsRun, root: number, seen: Set<number>, groups: Set<number>): Promise<boolean> {
  for (const p of seen) signal(p, "SIGSTOP");
  for (let i = 0; i < FREEZE_ROUNDS; i++) {
    const rows = await snapshot(ps, root);
    if (!rows) return false;
    const fresh = descendantsOf(rows, seen).filter((p) => !seen.has(p));
    for (const p of fresh) { seen.add(p); signal(p, "SIGSTOP"); }
    for (const r of rows) if (seen.has(r.pid) && r.pgid === r.pid) groups.add(r.pid);
    if (fresh.length === 0) return true;
  }
  return false;
}

/** Stops `root` and every process it started (see the file header). true = the first snapshot was whole, the root was
 *  there to read its tree, every freeze reached a fixed point, and every recorded process and group is gone; false
 *  otherwise (also when all of them are gone but the tree could not be read: what it was is not known). */
export async function stopTree(root: number, o: StopTreeOptions): Promise<boolean> {
  if (!Number.isSafeInteger(root) || root <= 1) return false;
  const ps = o.ps ?? runPs;
  const rootThere = alive(root);
  const first = await snapshot(ps, root);
  const seen = new Set(descendants(first ?? [], root));
  const groups = new Set<number>();
  let known = rootThere && first !== null;
  if (!(await freeze(ps, root, seen, groups))) known = false;
  // The root's own group is always reached: a task starts as its leader, and while the root holds its id no other
  // group can bear it.
  if (alive(root) || groupAlive(root)) groups.add(root);
  for (const p of seen) signal(p, "SIGTERM");
  for (const g of groups) signal(-g, "SIGTERM");
  for (const p of seen) signal(p, "SIGCONT");
  for (const g of groups) signal(-g, "SIGCONT");
  const left = () => [...seen].some(alive) || [...groups].some(groupAlive);
  const graceEnd = Date.now() + o.graceMs;
  let readAt = 0;
  while (Date.now() < graceEnd && left()) {
    if (Date.now() >= readAt) {
      // A process started meanwhile by one of them joins the tree (it is frozen and killed with the rest below).
      readAt = Date.now() + GRACE_READ_MS;
      const rows = await snapshot(ps, root);
      if (rows) for (const p of descendantsOf(rows, seen)) seen.add(p);
    }
    await pause(25);
  }
  if (left() && !(await freeze(ps, root, seen, groups))) known = false;
  for (const p of seen) if (alive(p)) signal(p, "SIGKILL");
  for (const g of groups) if (groupAlive(g)) signal(-g, "SIGKILL");
  const verifyEnd = Date.now() + o.verifyMs;
  for (;;) {
    if (!left()) return known;
    if (Date.now() >= verifyEnd) return false;
    await pause(25);
  }
}

/** Whether the recorded process is the one `ps` shows under that id: same id, the start time recorded at spawn and the
 *  binary with `exec` in its command line. "gone" = no process has the id; "other" = the id was reused (a stranger's
 *  process, never stopped); "unknown" = it lives but cannot be told apart (no start time recorded, `ps` failed or
 *  printed something unreadable). */
export type SameProcess = "same" | "other" | "gone" | "unknown";

export async function sameProcess(pid: number, started: string, bin: string, ps: PsRun = runPs): Promise<SameProcess> {
  if (!Number.isSafeInteger(pid) || pid <= 1) return "unknown";
  if (!alive(pid)) return "gone";
  if (!started) return "unknown";
  let out: string;
  try { out = await ps(["-o", "lstart=,command=", "-p", String(pid)]); } catch { return alive(pid) ? "unknown" : "gone"; }
  const line = out.split("\n").find((l) => l.trim()) ?? "";
  // lstart is a fixed 24-character date ("Thu Nov 20 10:00:00 2026").
  const m = /^\s*(\S+\s+\S+\s+\d+\s+[\d:]+\s+\d{4})\s+(.*)$/.exec(line);
  if (!m) return alive(pid) ? "unknown" : "gone";
  return m[1].replace(/\s+/g, " ") === started && m[2].includes(bin) && /\sexec\s/.test(` ${m[2]} `) ? "same" : "other";
}

/** Start time of a process as `ps` prints it (the key `sameProcess` compares); null when it is gone or unreadable. */
export async function startTimeOf(pid: number, ps: PsRun = runPs): Promise<string | null> {
  try {
    const out = (await ps(["-o", "lstart=", "-p", String(pid)])).trim();
    return out ? out.replace(/\s+/g, " ") : null;
  } catch { return null; }
}
