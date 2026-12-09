/** Obecność właściciela: HIDIdleTime z IOKit (ns od ostatniego klawisza / ruchu myszy).
 *  Asynchronicznie (execFile ioreg), z pamięcią podręczną: odczyt zwraca ostatnią znaną
 *  wartość od razu, a gdy jest starsza niż ttlMs, w tle zaczyna jedno nowe próbkowanie.
 *  Pierwszy odczyt daje null (brak danych = holdPolicy niczego nie zwalnia). Zero *Sync. */
import { execFile } from "node:child_process";
import { platform } from "node:os";

/** Jedno próbkowanie ioreg → ms bezczynności; null poza macOS albo przy błędzie. */
export function readHidIdleMs(): Promise<number | null> {
  if (platform() !== "darwin") return Promise.resolve(null);
  return new Promise((resolve) => {
    execFile("ioreg", ["-c", "IOHIDSystem", "-d", "4"], { timeout: 1500, maxBuffer: 8 * 1024 * 1024, encoding: "utf8" },
      (err, stdout) => {
        if (err) return resolve(null);
        const m = /"HIDIdleTime"\s*=\s*(\d+)/.exec(String(stdout));
        resolve(m ? Math.round(Number(m[1]) / 1e6) : null);
      });
  });
}

export class OwnerIdleSampler {
  private value: number | null = null;
  private at = -Infinity;
  private inFlight: Promise<void> | null = null;

  constructor(
    private readonly read: () => Promise<number | null> = readHidIdleMs,
    private readonly ttlMs = 5000,
    private readonly now: () => number = Date.now,
  ) {}

  /** Ostatnia znana wartość; gdy przeterminowana — leniwie odświeża w tle (najwyżej jedno ioreg naraz). */
  get(): number | null {
    if (this.now() - this.at >= this.ttlMs && !this.inFlight) {
      this.at = this.now();
      this.inFlight = Promise.resolve()
        .then(() => this.read())
        .then((ms) => { this.value = typeof ms === "number" && Number.isFinite(ms) ? ms : null; }, () => { this.value = null; })
        .finally(() => { this.inFlight = null; });
    }
    return this.value;
  }

  /** Dla testów: czeka na trwające próbkowanie. */
  settle(): Promise<void> {
    return this.inFlight ?? Promise.resolve();
  }
}
