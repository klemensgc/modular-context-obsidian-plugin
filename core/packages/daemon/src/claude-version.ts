/** Wersja Claude Code w `GET /api/health` demona (spec D5 v2 D5-20, §9.3; K0-15, K0-19, K0-19a; WP1-C8).
 *
 *  Cienka fasada nad `ClaudeCli` (`src/core/claude-cli.ts`, WP1-D2) — jedno źródło wyszukiwania binarki,
 *  wersji i `refresh()` dla zadań, rutyn i hooków (K0-19a: „D5 `claude-version.ts` wchłonięte”). Fasada nie
 *  ma własnego resolvera ani własnego `claude --version`:
 *  - `start()`: po starcie demona jedno `ClaudeCli.version()` w tle (wyszukiwanie z pamięcią 30 s, potem
 *    jedno `claude --version` ≤5 s przez `LoginEnv.childEnv`); `bins.claude === null` = jawne wyłączenie,
 *    bez spawnu (K0-19a, izolacja testów K0-37);
 *  - `refresh()`: `ClaudeCli.refresh()` (to samo, co `POST /api/tasks/rescan`, WP1-D7);
 *  - `info()`: `{path, version, minOk}` z migawki `ClaudeCli.info()` — pole `claude` w `/api/health`, które
 *    `dockd hooks status` czyta tym samym żądaniem co sondę serwera (CLI sam nie uruchamia `claude`).
 *    `null`, dopóki pierwsze wyszukiwanie binarki trwa (nie wiadomo jeszcze, czy jest — `hooks status` nie
 *    zgłasza wtedy `claude-missing`); `bins.claude === null` albo brak binarki → `{path: null, version: null,
 *    minOk: null}`; binarka znana, wersja jeszcze nie (albo sonda zawiodła) → `version: null, minOk: null`;
 *    `minOk = version ≥ MIN_CLAUDE` (`"2.1.303"`, `src/hooks/table.ts`). Wersja z `system/init` zadania
 *    (`ClaudeCli.noteInitVersion`) wygrywa z sondą — to ta sama migawka.
 *  Ścieżka binarki trafia wyłącznie do `/api/health` (lokalny klient; kontrakt K0-15 `claude.path`), nie do logów. */
import { ClaudeCli, claudeVersionAtLeast } from "./core/claude-cli";
import { MIN_CLAUDE } from "./hooks/table";

/** Pole `claude` w `/api/health` i w `dockd hooks … --json` (K0-15). */
export interface ClaudeVersionInfo { path: string | null; version: string | null; minOk: boolean | null }

/** `ClaudeCli.info()` → `{path, version, minOk}` (czysta funkcja; `null` = wyszukiwanie jeszcze nie skończone). */
export function claudeVersionInfo(cli: Pick<ClaudeCli, "info">, min: string = MIN_CLAUDE): ClaudeVersionInfo | null {
  const i = cli.info();
  if (i.disabled || (i.resolvedAt !== null && !i.found)) return { path: null, version: null, minOk: null };
  if (i.resolvedAt === null) return null;
  return { path: i.path, version: i.version, minOk: claudeVersionAtLeast(i.version, min) };
}

export class ClaudeVersionProbe {
  private started: Promise<void> | null = null;

  constructor(readonly cli: ClaudeCli) {}

  /** Jedna sonda w tle po starcie demona (idempotentne; wynik czyta `info()`). Nie rzuca. */
  start(): Promise<void> {
    this.started ??= this.cli.version().then(() => undefined, () => undefined);
    return this.started;
  }

  /** Ponowne wyszukiwanie, wersja i logowanie (`ClaudeCli.refresh()`; `POST /api/tasks/rescan`, K0-19). */
  async refresh(): Promise<ClaudeVersionInfo | null> {
    await this.cli.refresh();
    return this.info();
  }

  /** Migawka dla `/api/health` (bez wywołań procesów). */
  info(): ClaudeVersionInfo | null {
    return claudeVersionInfo(this.cli);
  }
}
