/** WP-REMOTE (plan §4 „Dziennik”): audyt furtki w <dir>/audit/remote-YYYY-MM.jsonl (katalog 0700, pliki 0600).
 *  Bliźniak `InputAudit` (input-service.ts) z innym prefiksem pliku i białą listą pól:
 *  `{v, ts, ev, device, kind, row, sid, outcome, reason, len}` — nigdy treść, hasło, żeton, klucz ani adres push. */
import { appendFile, chmod, lstat, mkdir } from "node:fs/promises";
import { join } from "node:path";

export interface RemoteAuditRecord {
  ts: number;
  ev: string;
  device?: string | null;
  kind?: string | null;
  row?: string | null;
  sid?: string | null;
  outcome: string;
  reason?: string | null;
  len?: number | null;
}

const SAFE = /^[A-Za-z0-9:._-]{0,80}$/;
const safe = (v: unknown): string | null => (typeof v === "string" && SAFE.test(v) ? v : null);

export class RemoteAudit {
  errors = 0;
  private queue: Promise<void> = Promise.resolve();
  private dirReady: Promise<void> | null = null;
  private readonly chmodded = new Set<string>();

  constructor(readonly dir: string, private readonly log: (event: string, fields?: Record<string, string | number | boolean | null>) => void = () => undefined) {}

  static fileFor(dir: string, ts: number): string {
    const d = new Date(ts);
    return join(dir, `remote-${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}.jsonl`);
  }

  write(r: RemoteAuditRecord): void {
    // Tylko pola z białej listy i tylko bezpieczne znaki — żadnej treści wpisanej przez klienta.
    const rec = { v: 1, ts: r.ts, ev: safe(r.ev) ?? "other", device: safe(r.device), kind: safe(r.kind), row: safe(r.row),
      sid: safe(r.sid), outcome: safe(r.outcome) ?? "other", reason: safe(r.reason),
      len: typeof r.len === "number" && Number.isSafeInteger(r.len) ? r.len : null };
    const line = JSON.stringify(rec) + "\n";
    const file = RemoteAudit.fileFor(this.dir, r.ts);
    this.queue = this.queue.then(async () => {
      try {
        await this.ensureDir();
        await appendFile(file, line, { mode: 0o600 });
        if (!this.chmodded.has(file)) { await chmod(file, 0o600); this.chmodded.add(file); }
      } catch (e) {
        this.errors++;
        const code = (e as { code?: string })?.code ?? "write";
        this.log("remote.audit.write-failed", { code: /^[A-Z0-9_]{1,32}$/.test(code) ? code : "other" });
      }
    });
  }

  flush(): Promise<void> { return this.queue; }

  private ensureDir(): Promise<void> {
    this.dirReady ??= (async () => {
      await mkdir(this.dir, { recursive: true, mode: 0o700 });
      const st = await lstat(this.dir);
      if (st.isSymbolicLink() || !st.isDirectory()) throw Object.assign(new Error("audit dir"), { code: "ESYMLINK" });
      if ((st.mode & 0o077) !== 0) await chmod(this.dir, 0o700);
    })().catch((e) => { this.dirReady = null; throw e; });
    return this.dirReady;
  }
}
