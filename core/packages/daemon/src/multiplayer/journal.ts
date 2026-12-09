/** Multiplayer: the full-content journal (A13), `multiplayer/log-YYYY-MM.jsonl`, 0600, opened with O_APPEND|O_NOFOLLOW,
 *  no retention. A documented exception to "audit without content": it keeps the request, attachment and answer
 *  text AFTER secret masking, on both sides. It is separate from the service log and from `audit/`, which stay
 *  without content. */
import { constants } from "node:fs";
import { open } from "node:fs/promises";
import { join } from "node:path";
import { maskForPeer } from "./mask";
import type { JournalEvent } from "./types";

export class MpJournal {
  private queue: Promise<void> = Promise.resolve();
  errors = 0;
  constructor(readonly dir: string, private readonly now: () => number = Date.now) {}

  static fileFor(dir: string, ts: number): string {
    const d = new Date(ts);
    return join(dir, `log-${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}.jsonl`);
  }

  append(e: JournalEvent): Promise<void> {
    const ts = this.now();
    const content = e.content ? Object.fromEntries(Object.entries(e.content).filter(([, v]) => typeof v === "string")
      .map(([k, v]) => [k, maskForPeer(v as string).text])) : undefined;
    const line = JSON.stringify({ v: 1, ts, ev: e.ev, side: e.side, taskId: e.taskId ?? null, peer: e.peer ?? null, kind: e.kind ?? null,
      hashes: e.hashes ?? null, ...(content ? { content } : {}), ...(e.counts ? { counts: e.counts } : {}),
      ...(e.caller ? { caller: e.caller } : {}), ...(e.route ? { route: e.route } : {}), ...(e.verdict ? { verdict: e.verdict } : {}),
      ...(e.exec ? { exec: e.exec } : {}) }) + "\n";
    const file = MpJournal.fileFor(this.dir, ts);
    this.queue = this.queue.then(async () => {
      const fh = await open(file, constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW, 0o600);
      try { await fh.chmod(0o600); await fh.write(line); } finally { await fh.close(); }
    }).catch(() => { this.errors++; });
    return this.queue;
  }

  flush(): Promise<void> { return this.queue; }
}
