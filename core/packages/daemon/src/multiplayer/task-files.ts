/** Multiplayer: files handed to agents, `multiplayer/files/<taskId>/` (directory 0700, files 0600). The prompt names
 *  them; the agent reads them with its own tools. Names are fixed by code (`request.md`, `answer.md`,
 *  `attachment-<sanitized name>`), never taken as a path from the other side. */
import { join } from "node:path";
import { FILES_DIR } from "./constants";
import { ensurePrivateDir, writeTextAtomic } from "./fsx";

const SAFE_ID = /^mp[a-z]_[0-9a-f]{24}$/;

export function safeFileName(name: string): string {
  const s = name.replace(/[^A-Za-z0-9._-]/g, "_").replace(/^\.+/, "_").slice(0, 100);
  return s || "attachment.txt";
}

export class TaskFiles {
  constructor(private readonly root: string) {}

  dirOf(taskId: string): string {
    if (!SAFE_ID.test(taskId)) throw new Error("bad task id");
    return join(this.root, FILES_DIR, taskId);
  }

  async write(taskId: string, name: string, text: string): Promise<string> {
    await ensurePrivateDir(join(this.root, FILES_DIR));
    const dir = this.dirOf(taskId);
    await ensurePrivateDir(dir);
    const path = join(dir, name);
    await writeTextAtomic(path, text);
    return path;
  }
}
