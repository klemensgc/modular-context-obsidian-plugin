/** Magazyn stanu sesji: trzyma `State` reduktora (state.ts), powiadamia
 *  subskrybentów o widocznych zmianach i zapisuje migawkę na dysk z opóźnieniem.
 *
 *  Zapis: snapshotForStorage (bez pending i pól technicznych) → plik tymczasowy
 *  obok docelowego → rename (atomowo w obrębie katalogu). Tylko asynchroniczne fs.
 *  Nieudany zapis zostawia zmianę „do zapisu”: ponowienie z rosnącym odstępem (RetryingWriter), nowe zdarzenia
 *  w tym czasie nie wymuszają kolejnych prób, a close() robi ostatnią próbę.
 *  Logi niosą wyłącznie klasę błędu (kod/nazwę), nigdy treść migawki. */
import { randomBytes } from "node:crypto";
import { mkdir, readFile, rename, unlink, writeFile } from "node:fs/promises";
import { dirname } from "node:path";
import { emptyState, reduce, restoreFromStorage, snapshotForStorage, type AgentEvent, type State } from "./state";
import { RetryingWriter, type WriterStatus } from "./core/retrying-writer";

export interface SessionStoreOptions {
  now?: () => number;
  /** Ścieżka migawki; null/brak = bez zapisu na dysk. */
  persistPath?: string | null;
  /** Opóźnienie zapisu po pierwszej zmianie (ms); kolejne zmiany w tym oknie dołączają do tego samego zapisu. */
  persistDelayMs?: number;
  /** Logger (domyślnie console.warn). Dostaje tylko klasy błędów. */
  log?: (message: string) => void;
  /** Odstępy ponowień po nieudanym zapisie (ms); domyślnie jak RetryingWriter. */
  retryDelaysMs?: readonly number[];
}

export interface SessionDispatchResult {
  /** rev stanu wzrósł — coś widocznego się zmieniło. */
  changed: boolean;
  /** requestId wyparte przez to zdarzenie; mostek rozstrzyga je pustą odpowiedzią `{}`. */
  superseded: string[];
}

export type SessionChangeListener = (state: State, info: { event: AgentEvent | null; superseded: string[] }) => void;

const DEFAULT_PERSIST_DELAY_MS = 2_000;

/** Klasa błędu bez treści: kod systemowy albo nazwa konstruktora. */
export function errorClass(error: unknown): string {
  if (error && typeof error === "object") {
    const code = (error as { code?: unknown }).code;
    if (typeof code === "string" && /^[A-Z0-9_]{1,32}$/.test(code)) return code;
    const name = (error as { name?: unknown }).name;
    if (typeof name === "string" && /^[A-Za-z0-9_]{1,64}$/.test(name)) return name;
  }
  return "unknown";
}

export class SessionStore {
  private current: State = emptyState();
  private readonly listeners = new Set<SessionChangeListener>();
  private readonly now: () => number;
  private readonly persistPath: string | null;
  private readonly persistDelayMs: number;
  private readonly log: (message: string) => void;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private readonly writer: RetryingWriter | null;
  private closed = false;

  constructor(opts: SessionStoreOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.persistPath = opts.persistPath ?? null;
    this.persistDelayMs = Math.max(0, opts.persistDelayMs ?? DEFAULT_PERSIST_DELAY_MS);
    this.log = opts.log ?? ((message) => console.warn(message));
    const path = this.persistPath;
    this.writer = path ? new RetryingWriter({
      // Migawka z chwili zapisu: ponowienie niesie też zmiany, które przyszły po błędzie.
      write: () => writeAtomic(path, snapshotForStorage(this.current)),
      onError: (error) => this.log(`[session-store] zapis migawki nieudany: ${errorClass(error)}`),
      ...(opts.retryDelaysMs ? { delaysMs: opts.retryDelaysMs } : {}),
    }) : null;
  }

  get state(): State {
    return this.current;
  }

  dispatch(ev: AgentEvent): SessionDispatchResult {
    const prev = this.current;
    const next = reduce(prev, ev);
    this.current = next;
    // reduce ustawia lastSuperseded wyłącznie dla bieżącego zdarzenia.
    const superseded = next === prev ? [] : next.lastSuperseded;
    const changed = next.rev > prev.rev;
    if (changed) {
      this.schedulePersist();
      this.emit(ev, superseded);
    }
    return { changed, superseded };
  }

  onChange(cb: SessionChangeListener): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  /** Odtworzenie z dysku. Brak pliku = nic; błąd odczytu = pusty stan + log klasy błędu.
   *  Pending nigdy nie wracają (restoreFromStorage je pomija). */
  async load(): Promise<void> {
    if (!this.persistPath) return;
    let text: string;
    try {
      text = await readFile(this.persistPath, "utf8");
    } catch (error) {
      if (errorClass(error) !== "ENOENT") this.log(`[session-store] odczyt migawki nieudany: ${errorClass(error)}`);
      return;
    }
    let snapshot: unknown;
    try {
      snapshot = JSON.parse(text);
    } catch (error) {
      // Uszkodzona migawka: pusty stan (następny zapis ją nadpisze), w logu tylko klasa błędu.
      this.log(`[session-store] migawka nieczytelna: ${errorClass(error)}`);
      return;
    }
    const prev = this.current;
    if (!Object.keys(prev.sessions).length) {
      // Pusty magazyn: przejmujemy migawkę w całości (także jej rev — rośnie monotonicznie przez restarty).
      const restored = restoreFromStorage(snapshot, this.now());
      if (!Object.keys(restored.sessions).length) return;
      this.current = { ...restored, rev: Math.max(restored.rev, prev.rev) + 1 };
      this.emit(null, []);
      return;
    }
    // Zdarzenia przyszły przed load(): dokładamy tylko sesje, których stan jeszcze nie zna.
    this.dispatch({ kind: "restore", at: this.now(), snapshot });
  }

  /** Zapisuje zaległą zmianę (także tę po nieudanym zapisie: ostatnia próba) i kończy planowanie kolejnych zapisów. */
  async close(): Promise<void> {
    this.closed = true;
    if (this.timer) { clearTimeout(this.timer); this.timer = null; this.writer?.request(); }
    this.writer?.stop();
    await this.writer?.flush();
  }

  /** Stan zapisu migawki: nieudane zapisy i zmiana czekająca na dysk. */
  saveStatus(): WriterStatus {
    return this.writer?.status() ?? { saveErrors: 0, pending: false };
  }

  private emit(event: AgentEvent | null, superseded: string[]): void {
    for (const cb of [...this.listeners]) {
      try { cb(this.current, { event, superseded }); }
      catch (error) { this.log(`[session-store] subskrybent rzucił: ${errorClass(error)}`); }
    }
  }

  private schedulePersist(): void {
    const writer = this.writer;
    if (!writer || this.closed || this.timer) return;
    // Zapis po błędzie czeka na ponowienie (migawka z chwili zapisu obejmie tę zmianę).
    if (writer.status().pending) return;
    this.timer = setTimeout(() => {
      this.timer = null;
      if (!this.closed && !writer.status().pending) writer.request();
    }, this.persistDelayMs);
    this.timer.unref?.();
  }
}

async function writeAtomic(path: string, data: string): Promise<void> {
  await mkdir(dirname(path), { recursive: true });
  const tmp = `${path}.${process.pid}.${randomBytes(6).toString("hex")}.tmp`;
  try {
    await writeFile(tmp, data, { encoding: "utf8", mode: 0o600 });
    await rename(tmp, path);
  } catch (error) {
    await unlink(tmp).catch(() => undefined);
    throw error;
  }
}
