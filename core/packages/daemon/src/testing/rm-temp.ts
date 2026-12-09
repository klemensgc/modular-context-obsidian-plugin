/** Sprzątanie katalogów tymczasowych testów, do których usługa może jeszcze dopisywać.
 *
 *  `rmSync(dir, { recursive: true })` usuwa najpierw pliki, potem katalog. Gdy w tym czasie usługa (karta agenta,
 *  licznik `calls.json`, pamięć podręczna sędziego) kończy zapis atomowy (plik tymczasowy, potem `rename`), w katalogu
 *  przybywa wpis i `rmdir` kończy się `ENOTEMPTY` (albo `EBUSY`), co wywraca test, który sam przeszedł.
 *
 *  - `rmTemp(dir)`: to samo usunięcie z ponowieniami Node (`maxRetries` ponawia przy `ENOTEMPTY`, `EBUSY`, `EPERM`,
 *    `EMFILE`, `ENFILE`), wołane po zatrzymaniu usługi.
 *  - `rmTempWhenQuiet(dir)`: najpierw czeka, aż drzewo katalogu przestanie się zmieniać (domknięte zapisy po
 *    `stop()`), najwyżej `maxMs`, potem `rmTemp`. Dla katalogów, do których usługa pisze w tle. */
import { readdirSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";

export function rmTemp(dir: string): void {
  rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
}

/** Odcisk drzewa: ścieżki z rozmiarem i czasem zmiany (bez treści). Brak katalogu = pusty odcisk. */
function treePrint(dir: string): string {
  const out: string[] = [];
  const walk = (d: string, depth: number) => {
    let names: string[];
    try { names = readdirSync(d); } catch { return; }
    for (const n of names.sort()) {
      const p = join(d, n);
      try {
        const s = statSync(p);
        out.push(`${p}:${s.size}:${s.mtimeMs}`);
        if (s.isDirectory() && depth < 8) walk(p, depth + 1);
      } catch { out.push(`${p}:gone`); }
    }
  };
  walk(dir, 0);
  return out.join("\n");
}

export async function rmTempWhenQuiet(dir: string, opts: { quietMs?: number; maxMs?: number } = {}): Promise<void> {
  const quietMs = opts.quietMs ?? 150;
  const end = Date.now() + (opts.maxMs ?? 5_000);
  let last = treePrint(dir);
  let since = Date.now();
  while (Date.now() < end && Date.now() - since < quietMs) {
    await new Promise((res) => setTimeout(res, 25));
    const now = treePrint(dir);
    if (now !== last) { last = now; since = Date.now(); }
  }
  rmTemp(dir);
}
