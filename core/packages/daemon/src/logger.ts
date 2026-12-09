/** Log demona: wyłącznie klasy zdarzeń i krótkie pola techniczne (pid, kod błędu, liczby).
 *  ZERO treści hooków, promptów i tekstu wysyłek — wołający przekazuje tylko identyfikatory
 *  i klasy, a logger dodatkowo przycina i neutralizuje stringi. Zapis asynchroniczny
 *  (kolejka), rotacja przy maxBytes (jeden plik .1). */
import { appendFile, mkdir, rename, stat } from "node:fs/promises";
import { dirname } from "node:path";

export type LogFields = Record<string, string | number | boolean | null | undefined>;

export interface LoggerOptions {
  /** Próg rotacji (domyślnie 5 MB). */
  maxBytes?: number;
  now?: () => Date;
  /** Kopia linii (np. stderr w trybie interaktywnym); domyślnie brak. */
  mirror?: (line: string) => void;
}

const SAFE_KEY = /^[A-Za-z][\w.-]{0,40}$/;

/** Wartość pola → bezpieczny token: bez nowych linii i cudzysłowów, maks. 200 znaków. */
export function logValue(v: string | number | boolean | null | undefined): string {
  if (v === null || v === undefined) return "-";
  if (typeof v !== "string") return String(v);
  return v.slice(0, 200).replace(/[\r\n"\\\u0000-\u001f]/g, "?").replace(/\s/g, "_") || "\"\"";
}

export function formatLogLine(at: Date, event: string, fields: LogFields = {}): string {
  const ev = /^[a-z][\w.-]{0,60}$/i.test(event) ? event : "event.invalid";
  const parts = [at.toISOString(), ev];
  for (const [k, v] of Object.entries(fields)) {
    if (!SAFE_KEY.test(k) || v === undefined) continue;
    parts.push(`${k}=${logValue(v)}`);
  }
  return parts.join(" ") + "\n";
}

export class DockLogger {
  private queue: Promise<void> = Promise.resolve();
  private size: number | null = null;
  private readonly maxBytes: number;
  private readonly now: () => Date;
  private readonly mirror?: (line: string) => void;

  constructor(readonly file: string, opts: LoggerOptions = {}) {
    this.maxBytes = opts.maxBytes ?? 5 * 1024 * 1024;
    this.now = opts.now ?? (() => new Date());
    this.mirror = opts.mirror;
  }

  log(event: string, fields?: LogFields): void {
    const line = formatLogLine(this.now(), event, fields);
    try { this.mirror?.(line); } catch {}
    this.queue = this.queue.then(() => this.write(line)).catch(() => undefined);
  }

  /** Czeka na zapis wszystkich linii z kolejki. */
  flush(): Promise<void> {
    return this.queue;
  }

  private async write(line: string): Promise<void> {
    if (this.size === null) {
      await mkdir(dirname(this.file), { recursive: true, mode: 0o700 }).catch(() => undefined);
      this.size = await stat(this.file).then((s) => s.size, () => 0);
    }
    const bytes = Buffer.byteLength(line);
    if (this.size + bytes > this.maxBytes && this.size > 0) {
      await rename(this.file, this.file + ".1").catch(() => undefined);
      this.size = 0;
    }
    await appendFile(this.file, line, { mode: 0o600 });
    this.size += bytes;
  }
}

/** Klasa błędu do logu: kod systemowy albo nazwa, nigdy message (bywa argv/stderr/ścieżką z treścią). */
export function errorClass(e: unknown): string {
  const code = (e as { code?: unknown } | null)?.code;
  if (typeof code === "string" && /^[A-Z0-9_]{2,40}$/.test(code)) return code;
  const name = (e as { name?: unknown } | null)?.name;
  return typeof name === "string" && /^\w{1,40}$/.test(name) ? name : "Error";
}

/** console.* demona → klasa zdarzenia w DockLogger (`console.warn tag=mc_dock err=ETIMEDOUT`).
 *  Z argumentów zostaje tylko znacznik w nawiasach z początku pierwszego stringa i klasa
 *  ewentualnego błędu — nigdy treść. Pliki StandardOut/ErrorPath launchd zostają na awarie
 *  sprzed startu loggera. Zwraca funkcję przywracającą. */
export function routeConsole(log: (event: string, fields?: LogFields) => void, target: Pick<Console, "log" | "info" | "warn" | "error"> = console): () => void {
  const levels = ["log", "info", "warn", "error"] as const;
  const orig = Object.fromEntries(levels.map((l) => [l, target[l]])) as Record<(typeof levels)[number], Console["log"]>;
  for (const level of levels) {
    target[level] = (...args: unknown[]) => {
      const first = typeof args[0] === "string" ? args[0] : "";
      const tag = /^\[([\w .-]{1,30})\]/.exec(first)?.[1] ?? null;
      const err = args.find((a) => a instanceof Error);
      log(`console.${level}`, { tag, ...(err ? { err: errorClass(err) } : {}) });
    };
  }
  return () => { for (const level of levels) target[level] = orig[level]; };
}

/** Pliki logów demona przy starcie: katalog logów 0700 (gdy nasz i nie MC_DOCK_DIR — ten
 *  utwardza ensureDir), pliki launchd 0600 i przycięte powyżej maxBytes (kopia do .1, potem
 *  truncate — launchd trzyma deskryptor O_APPEND, więc rename nic by nie dał). */
export async function hardenLogFiles(o: { logDir: string; files: string[]; maxBytes?: number; ownDir?: boolean }): Promise<void> {
  const { chmod, copyFile, lstat: lst, truncate } = await import("node:fs/promises");
  const max = o.maxBytes ?? 5 * 1024 * 1024;
  if (o.ownDir !== false) {
    try {
      const st = await lst(o.logDir);
      const mine = typeof process.getuid !== "function" || st.uid === process.getuid();
      if (st.isDirectory() && !st.isSymbolicLink() && mine && (st.mode & 0o077) !== 0) await chmod(o.logDir, 0o700);
    } catch {}
  }
  for (const f of o.files) {
    try {
      const st = await lst(f);
      if (!st.isFile()) continue;
      if ((st.mode & 0o077) !== 0) await chmod(f, 0o600);
      if (st.size > max) {
        await copyFile(f, `${f}.1`);
        await chmod(`${f}.1`, 0o600);
        await truncate(f, 0);
      }
    } catch {}
  }
}
