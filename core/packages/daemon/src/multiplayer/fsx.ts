/** Multiplayer: small file helpers. Directory 0700 (never a symlink), files 0600 written atomically (tmp + rename),
 *  one write queue per file. A file that does not parse is moved aside as `<name>.bad-<ts>` and read as empty. */
import { randomBytes } from "node:crypto";
import { chmod, lstat, mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";

export async function ensurePrivateDir(dir: string): Promise<void> {
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const st = await lstat(dir);
  if (st.isSymbolicLink() || !st.isDirectory()) throw new Error("multiplayer directory is not a plain directory");
  if ((st.mode & 0o777) !== 0o700) await chmod(dir, 0o700);
}

/** Reads JSON; missing file = null; unreadable/unparsable or symlink = moved aside, null. */
export async function readJsonFile(path: string, now: () => number = Date.now): Promise<unknown> {
  let st;
  try { st = await lstat(path); } catch { return null; }
  if (st.isSymbolicLink() || !st.isFile()) {
    await rename(path, `${path}.bad-${now()}`).catch(() => undefined);
    return null;
  }
  try { return JSON.parse(await readFile(path, "utf8")); } catch {
    await rename(path, `${path}.bad-${now()}`).catch(() => undefined);
    return null;
  }
}

export async function writeJsonAtomic(path: string, data: unknown): Promise<void> {
  const tmp = `${path}.tmp-${randomBytes(6).toString("hex")}`;
  try {
    await writeFile(tmp, JSON.stringify(data), { mode: 0o600, flag: "wx" });
    await chmod(tmp, 0o600);
    await rename(tmp, path);
  } catch (e) {
    await unlink(tmp).catch(() => undefined);
    throw e;
  }
}

/** Serial writer: the latest snapshot wins, writes never overlap. */
export class AtomicJsonFile {
  private queue: Promise<void> = Promise.resolve();
  errors = 0;
  constructor(readonly path: string, private readonly onError: (e: unknown) => void = () => undefined) {}
  write(snapshot: () => unknown): Promise<void> {
    return this.commit(snapshot).catch(() => undefined);
  }
  /** Queues a write of the current snapshot and rejects when it fails (the caller reports the change as not saved).
   *
   *  `written` runs inside the same queue step, right after the file is on disk and before the next queued snapshot is
   *  taken: a durable change applied there to memory is part of every later snapshot, so two durable changes of
   *  different records in one file never overwrite each other. A snapshot that throws (a precondition of the caller,
   *  checked when the step runs) writes nothing and is not counted as a disk error. */
  commit(snapshot: () => unknown, written?: () => void): Promise<void> {
    const p = this.queue.then(async () => {
      const data = snapshot();
      try { await writeJsonAtomic(this.path, data); } catch (e) {
        this.errors++;
        this.onError(e);
        throw e;
      }
      written?.();
    });
    this.queue = p.catch(() => undefined);
    return p;
  }
  flush(): Promise<void> { return this.queue; }
}

/** A change is in effect in this process but was not written to disk (the caller may retry). */
export class PersistError extends Error {
  constructor(readonly why: string) { super("not-saved"); }
}

/** Class of a write failure for an answer (errno code only, never a path). */
export function persistCause(e: unknown): string {
  const code = (e as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^E[A-Z]{2,15}$/.test(code) ? code : "io-error";
}

/** Writes a text file atomically with 0600 (tmp + rename, never through a symlink). */
export async function writeTextAtomic(path: string, text: string): Promise<void> {
  const tmp = `${path}.tmp-${randomBytes(6).toString("hex")}`;
  try {
    await writeFile(tmp, text, { mode: 0o600, flag: "wx" });
    await chmod(tmp, 0o600);
    await rename(tmp, path);
  } catch (e) {
    await unlink(tmp).catch(() => undefined);
    throw e;
  }
}
