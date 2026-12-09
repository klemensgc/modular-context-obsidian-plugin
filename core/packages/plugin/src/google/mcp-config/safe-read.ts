// Bounded, non-blocking reads of small JSON files from the user's disk.
// A named pipe would block readFileSync forever (and Obsidian with it), a huge file would be read whole,
// and a symlink inside the sidecar could point the plugin at a file it never wrote.

import { closeSync, constants, fstatSync, openSync, readSync } from "node:fs";

export const MAX_SIDECAR_FILE_BYTES = 256 * 1024;

export type SmallFileRead =
  | { kind: "absent" }
  | { kind: "ok"; text: string }
  | { kind: "refused"; reason: string };

export function readSmallFile(
  path: string,
  opts: { maxBytes?: number; followSymlinks?: boolean } = {},
): SmallFileRead {
  const maxBytes = opts.maxBytes ?? MAX_SIDECAR_FILE_BYTES;
  const flags =
    constants.O_RDONLY | constants.O_NONBLOCK | (opts.followSymlinks ? 0 : constants.O_NOFOLLOW);
  let fd: number;
  try {
    fd = openSync(path, flags);
  } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return { kind: "absent" };
    if (code === "ELOOP" || code === "EMLINK") return { kind: "refused", reason: "symlink" };
    return { kind: "refused", reason: code ?? "open failed" };
  }
  try {
    const st = fstatSync(fd);
    if (!st.isFile()) return { kind: "refused", reason: "not a regular file" };
    if (st.size > maxBytes) return { kind: "refused", reason: "file too large" };
    const buf = Buffer.alloc(st.size);
    let off = 0;
    while (off < st.size) {
      const n = readSync(fd, buf, off, st.size - off, off);
      if (n <= 0) break;
      off += n;
    }
    return { kind: "ok", text: buf.subarray(0, off).toString("utf8") };
  } catch (err) {
    return { kind: "refused", reason: (err as NodeJS.ErrnoException).code ?? "read failed" };
  } finally {
    closeSync(fd);
  }
}

/** JSON object from a small regular file, or null when absent, refused or malformed. */
export function readSmallJson<T>(path: string, opts?: { maxBytes?: number; followSymlinks?: boolean }): T | null {
  const r = readSmallFile(path, opts);
  if (r.kind !== "ok") return null;
  try {
    const v = JSON.parse(r.text) as unknown;
    return v && typeof v === "object" ? (v as T) : null;
  } catch {
    return null;
  }
}
