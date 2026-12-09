/** Zapis stanu w tle z ponawianiem: zapisy łączone (jeden w locie), nieudany zapis wraca po 1 s, 5 s, potem
 *  co 30 s, aż się uda. `flush()` czeka na trwający zapis i od razu próbuje zaległy (zamykanie, testy).
 *  `status()` mówi, ile zapisów się nie udało i czy zmiana czeka na dysk. */

/** Opóźnienia kolejnych prób po nieudanym zapisie (ms); ostatnie powtarza się bez końca. */
export const RETRY_DELAYS_MS: readonly number[] = [1000, 5000, 30_000];

export interface WriterStatus {
  /** Nieudane zapisy od startu. */
  saveErrors: number;
  /** Zmiana w pamięci czeka na zapis (po błędzie albo w trakcie zapisu). */
  pending: boolean;
}

export interface RetryingWriterOptions {
  /** Jeden zapis; rzuca przy błędzie. */
  write: () => Promise<void>;
  /** Wywołane przy każdym nieudanym zapisie (log klasy błędu). */
  onError?: (e: unknown) => void;
  delaysMs?: readonly number[];
  /** Trwała odmowa (np. plik ustawień nowszej wersji): bez ponowień, bez licznika błędów i jeden wpis `onError`
   *  do pierwszego udanego zapisu; nowa zmiana próbuje raz. */
  permanent?: (e: unknown) => boolean;
}

export class RetryingWriter {
  private dirty = false;
  private writing: Promise<void> | null = null;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private failures = 0;
  private errors = 0;
  private stopped = false;
  private refusedLogged = false;
  private readonly delays: readonly number[];

  constructor(private readonly o: RetryingWriterOptions) {
    this.delays = o.delaysMs?.length ? o.delaysMs : RETRY_DELAYS_MS;
  }

  /** Zmiana w pamięci: zapis teraz albo zaraz po trwającym. */
  request(): void {
    if (this.stopped) return;
    this.dirty = true;
    this.start();
  }

  /** Czeka na trwający zapis; zaległy (po błędzie) próbuje od razu, raz. */
  async flush(): Promise<void> {
    while (this.writing) await this.writing;
    if (!this.dirty) return;
    this.clearTimer();
    this.writing = this.run().finally(() => { this.writing = null; });
    await this.writing;
  }

  /** Czeka na trwający zapis bez dodatkowej próby (wynik pierwszej próby po `request()`). */
  async idle(): Promise<void> {
    while (this.writing) await this.writing;
  }

  /** Bez nowych zapisów i bez ponowień w tle; `flush()` nadal próbuje zaległy zapis. */
  stop(): void {
    this.stopped = true;
    this.clearTimer();
  }

  status(): WriterStatus {
    return { saveErrors: this.errors, pending: this.dirty };
  }

  private start(): void {
    if (this.writing) return;
    this.clearTimer();
    this.writing = this.run().finally(() => { this.writing = null; });
  }

  private async run(): Promise<void> {
    while (this.dirty) {
      this.dirty = false;
      try {
        await this.o.write();
        this.failures = 0;
        this.refusedLogged = false;
      } catch (e) {
        if (this.o.permanent?.(e)) {
          if (!this.refusedLogged) {
            this.refusedLogged = true;
            try { this.o.onError?.(e); } catch { /* log jest dodatkiem */ }
          }
          continue;
        }
        this.dirty = true;
        this.failures++;
        this.errors++;
        try { this.o.onError?.(e); } catch { /* log jest dodatkiem */ }
        this.schedule();
        return;
      }
    }
  }

  private schedule(): void {
    if (this.stopped || this.timer) return;
    const ms = this.delays[Math.min(this.failures - 1, this.delays.length - 1)];
    this.timer = setTimeout(() => {
      this.timer = null;
      if (this.dirty && !this.stopped) this.start();
    }, ms);
    this.timer.unref?.();
  }

  private clearTimer(): void {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
  }
}
