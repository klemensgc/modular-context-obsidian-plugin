/** AppleScript demona pod moduleONE.app (K0-04, K0-04a, spec D5 v2 §9.2 = P14, D3 v2 §4.7 = W10).
 *
 *  Pod aplikacją (`MC_DOCK_SUPERVISOR=stdin`, K0-03) demon NIE uruchamia `/usr/bin/osascript` sam:
 *  system zapytałby wtedy o zgodę Automatyzacji dla gołego node, bez `NSAppleEventsUsageDescription`
 *  i bez tożsamości aplikacji. `hostOsaRunner` wysyła ten sam skrypt i dane (`osaArgs(script, argv)` z
 *  terminal-app.ts, spakowane niżej) ramką `osa` przez host.sock do hosta `hello {app:"moduleone"}`, a aplikacja
 *  uruchamia osascript jako swoje dziecko i oddaje wynik. Brak hosta, rozłączenie, przekroczony czas
 *  albo zły kształt wyniku = spawnError `NO_HOST` — nigdy powrót do lokalnego osascript. Bez nadzorcy
 *  (launchd, ręczne `dockd run`) wykonawcą zostaje `defaultOsaRunner` (ścieżka jak dziś).
 *
 *  Pakowanie argv: `osaArgs` daje parę `-e` na każdą linię skryptu, a skrypt `send` Terminala ma 31
 *  linii → 67 elementów, ponad limit ramki (64, HOST_OSA_LIMITS). Runner skleja więc początkowe linie
 *  `-e` w JEDEN `-e` z liniami rozdzielonymi `\n` (osascript i tak łączy kolejne `-e` znakiem nowej
 *  linii — ten sam skrypt), dane po `--` bez zmian. Lokalna ścieżka (`defaultOsaRunner`) dostaje argv
 *  jak dotąd.
 *  Do logu nic stąd nie idzie: argv niesie tekst do terminala i treść ekranu (TerminalApp loguje klasy). */
import type { HostCmdValue } from "@mc/shared";
import { osaArgsProblem } from "./host-wire";
import { OSA_LIMIT, OSA_NO_HOST, type OsaResult, type OsaRunner } from "./terminal-app";

/** Źródło hosta `osa` (HostRegistry.osaHost); atrapa w testach. */
export interface OsaHostSource {
  osaHost(): { osa(argv: string[], timeoutMs: number): Promise<HostCmdValue["osa"] | null> } | null;
}

const failed = (spawnError: string): OsaResult => ({ stdout: "", stderr: "", code: null, killed: false, spawnError });

/** argv `osaArgs` → ten sam skrypt w jednym `-e` (linie złączone `\n`), potem reszta bez zmian (`--` i
 *  dane). Bez początkowej pary `-e` — kopia bez zmian (walidacja ją odrzuci). */
export function packOsaArgs(args: readonly string[]): string[] {
  const lines: string[] = [];
  let i = 0;
  while (i + 1 < args.length && args[i] === "-e") { lines.push(args[i + 1]); i += 2; }
  return lines.length ? ["-e", lines.join("\n"), ...args.slice(i)] : [...args];
}

/** Wykonawca osascript przez host moduleONE. argv po `packOsaArgs`; limity sprawdzane przed wysłaniem
 *  (HOST_OSA_LIMITS: ≤ 64 elementy, ≤ 64 KB, `timeoutMs` ≤ 10 000, kształt `osaArgs`) → poza nimi
 *  `OSA_LIMIT` bez ramki. Host wybierany przy każdym wywołaniu (aplikacja może się połączyć po starcie
 *  demona). */
export function hostOsaRunner(registry: OsaHostSource): OsaRunner {
  return async (args, timeoutMs) => {
    const argv = Array.isArray(args) && args.every((a) => typeof a === "string") ? packOsaArgs(args) : args;
    if (osaArgsProblem(argv, timeoutMs) !== null) return failed(OSA_LIMIT);
    let host: ReturnType<OsaHostSource["osaHost"]> = null;
    try { host = registry.osaHost(); } catch {}
    if (!host) return failed(OSA_NO_HOST);
    let v: HostCmdValue["osa"] | null = null;
    try { v = await host.osa(argv, timeoutMs); } catch {}
    return v ? { stdout: v.stdout, stderr: v.stderr, code: v.code, killed: v.killed } : failed(OSA_NO_HOST);
  };
}

/** Wybór wykonawcy dla TerminalApp demona (`buildDaemonCoreDeps`): nadzorca `stdin` (moduleONE.app)
 *  → ramka `osa` do hosta moduleONE; brak nadzorcy → undefined, czyli `defaultOsaRunner` jak dziś. */
export function daemonOsaRunner(supervisor: "stdin" | null, registry: OsaHostSource): OsaRunner | undefined {
  return supervisor === "stdin" ? hostOsaRunner(registry) : undefined;
}
