/** Multiplayer, sender side: the one attachment. Either a text file inside the project directory of a session (every
 *  path component checked with lstat: no symlink anywhere, no `..`, a regular file, opened with O_NOFOLLOW and
 *  compared with the checked inode, UTF-8, at most 256 KB) or a text diff (at most 256 KB). Binary files are refused
 *  in stage 1: they cannot be masked or previewed. */
import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { lstat, open, realpath } from "node:fs/promises";
import { basename, extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { ATTACHMENT_MAX, FILENAME_MAX } from "./constants";
import type { AttachmentRecord } from "./types";

export type AttachmentErrorCode = "outside-project" | "symlink" | "not-file" | "not-found" | "too-large" | "binary" | "empty" | "bad-text" | "no-project";
export class AttachmentError extends Error {
  constructor(readonly code: AttachmentErrorCode) { super(code); }
}

const BIDI = /[‪-‮⁦-⁩]/;

const MEDIA: Record<string, string> = {
  ".md": "text/markdown", ".markdown": "text/markdown", ".txt": "text/plain", ".diff": "text/x-diff", ".patch": "text/x-patch",
  ".csv": "text/csv", ".json": "application/json", ".ts": "text/x-typescript", ".tsx": "text/x-typescript", ".js": "text/javascript",
  ".mjs": "text/javascript", ".cjs": "text/javascript", ".py": "text/x-python", ".swift": "text/x-swift", ".html": "text/html",
  ".css": "text/css", ".yaml": "application/yaml", ".yml": "application/yaml", ".toml": "application/toml",
};
export const mediaTypeOf = (name: string): string => MEDIA[extname(name).toLowerCase()] ?? "text/plain";

const sha = (t: string): string => createHash("sha256").update(t, "utf8").digest("hex");

function decodeText(buf: Buffer): string {
  if (buf.length === 0) throw new AttachmentError("empty");
  if (buf.includes(0)) throw new AttachmentError("binary");
  let t: string;
  try { t = new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch { throw new AttachmentError("binary"); }
  if (BIDI.test(t)) throw new AttachmentError("bad-text");
  return t;
}

/** Reads `path` (absolute or relative to `projectDir`) only when it stays inside the project. */
export async function readProjectFile(projectDir: string | null, path: string): Promise<AttachmentRecord> {
  if (!projectDir || !isAbsolute(projectDir)) throw new AttachmentError("no-project");
  if (typeof path !== "string" || !path || path.length > 1024 || path.includes("\u0000")) throw new AttachmentError("not-found");
  if (path.split(/[\\/]/).includes("..")) throw new AttachmentError("outside-project");
  let root: string;
  try { root = await realpath(projectDir); } catch { throw new AttachmentError("no-project"); }
  const lexRoot = resolve(projectDir);
  const target = resolve(lexRoot, path);
  const rel = relative(lexRoot, target);
  if (!rel || rel.startsWith("..") || isAbsolute(rel)) throw new AttachmentError("outside-project");
  // Every component below the project root must be a real directory / the final one a regular file, never a link.
  let cur = root;
  const segs = rel.split(sep);
  let last = null as Awaited<ReturnType<typeof lstat>> | null;
  for (const [i, s] of segs.entries()) {
    cur = join(cur, s);
    let st;
    try { st = await lstat(cur); } catch { throw new AttachmentError("not-found"); }
    if (st.isSymbolicLink()) throw new AttachmentError("symlink");
    if (i < segs.length - 1 && !st.isDirectory()) throw new AttachmentError("not-found");
    last = st;
  }
  if (!last || !last.isFile()) throw new AttachmentError("not-file");
  if (last.size > ATTACHMENT_MAX) throw new AttachmentError("too-large");
  const fh = await open(cur, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK).catch(() => { throw new AttachmentError("not-found"); });
  try {
    const st = await fh.stat();
    if (!st.isFile() || st.ino !== last.ino || st.dev !== last.dev) throw new AttachmentError("not-file");
    if (st.size > ATTACHMENT_MAX) throw new AttachmentError("too-large");
    const buf = Buffer.alloc(ATTACHMENT_MAX + 1);
    let n = 0;
    for (;;) {
      const { bytesRead } = await fh.read(buf, n, buf.length - n, n);
      if (bytesRead === 0) break;
      n += bytesRead;
      if (n > ATTACHMENT_MAX) throw new AttachmentError("too-large");
    }
    const text = decodeText(buf.subarray(0, n));
    const filename = basename(cur).slice(0, FILENAME_MAX);
    return { filename, mediaType: mediaTypeOf(filename), bytes: n, sha256: sha(text), text };
  } finally { await fh.close(); }
}

export function diffAttachment(diff: string): AttachmentRecord {
  if (typeof diff !== "string") throw new AttachmentError("bad-text");
  const bytes = Buffer.byteLength(diff, "utf8");
  if (bytes > ATTACHMENT_MAX) throw new AttachmentError("too-large");
  const text = decodeText(Buffer.from(diff, "utf8"));
  return { filename: "changes.diff", mediaType: "text/x-diff", bytes, sha256: sha(text), text };
}
