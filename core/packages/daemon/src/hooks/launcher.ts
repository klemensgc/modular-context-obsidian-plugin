/** Launcher hooków `<dir>/dock-hook.sh` (spec D5 v2 §6.2, D5-04, K0-01). Polecenie w ustawieniach
 *  Claude/Codexa zależy tylko od `<dir>` i portu (`MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe
 *  --agent <a> --port <p>`, `shimCommand` w `table.ts`); launcher niesie absolutne ścieżki node (`N`)
 *  i shima (`S` = `dock-hook.cjs` obok `dockd.cjs`: w bundlu `Contents/Resources/daemon/`, w instalacji
 *  deweloperskiej `dist/`), bez kopii shima w `<dir>`.
 *
 *  Zachowanie skryptu: brak wykonywalnego `N` albo czytelnego `S` → `exit 0`; czyści dokładnie 7
 *  zmiennych z K0-01 (`NODE_OPTIONS=--require …` i proxy z env nie mogą zepsuć, spowolnić ani
 *  przekierować `POST` na localhost); `MC_HOOK_PPID=$PPID` (proces, który uruchomił hook) dla pola
 *  `mc_ppid`; stdout i stderr node do `/dev/null` (stdout hooka `SessionStart` trafia do kontekstu
 *  sesji); **bez `exec`** i zawsze `exit 0` — fail-open także, gdy node zostanie zabity (podpis, JIT,
 *  AMFI, architektura). Plik ma 0600 i jest argumentem `/bin/sh`, bez bitu `x` (zapis: instalator).
 *
 *  Odstępstwo od dosłownego tekstu spec §6.2 (WP1-C4): wywołanie node jest w grupie
 *  `{ …; } >/dev/null 2>&1`, nie z przekierowaniem przy samym poleceniu. `/bin/sh` macOS (bash 3.2)
 *  po śmierci dziecka od sygnału wypisuje na SWÓJ stderr `…: line 7: <pid> Killed: 9 …` — dokładnie
 *  w scenariuszu AMFI/podpisu (R-7); przekierowanie grupy obejmuje też ten komunikat (sprawdzone:
 *  /bin/sh, bash, dash, zsh — kod 0 i pusty stderr; test `launcher fail-open`).
 *
 *  Czyste funkcje, bez I/O. `parseLauncher` odczytuje `N` i `S` (słowa `shellQuote` przez
 *  `shellSplit`) i porównuje bajty całego tekstu z `launcherScript(N, S)`: różnica = launcher
 *  zmieniony ręcznie (`null`; `hooks status` → `broken`). */
import { shellQuote, shellSplit } from "./shell";

/** Nazwa pliku launchera w `<dir>` (ścieżka: `DockPaths.hookLauncher`). */
export const LAUNCHER_NAME = "dock-hook.sh";
/** Tryb pliku launchera (uruchamiany jako argument `/bin/sh`, bez bitu `x`). */
export const LAUNCHER_MODE = 0o600;
/** Zmienne czyszczone przed uruchomieniem node — dokładnie lista K0-01, w tej kolejności. */
export const LAUNCHER_UNSET: ReadonlyArray<string> = Object.freeze([
  "NODE_OPTIONS", "NODE_PATH", "NODE_USE_ENV_PROXY", "HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy",
]);
export const LAUNCHER_HEADER = "#!/bin/sh\n# moduleONE: launcher hooków tablicy. Zapisany przez `dockd hooks install` — nie edytuj.\n";
const LAUNCHER_TAIL = [
  `[ -x "$N" ] && [ -r "$S" ] || exit 0`,
  `unset ${LAUNCHER_UNSET.join(" ")}`,
  `{ MC_HOOK_PPID=$PPID "$N" "$S" "$@"; } >/dev/null 2>&1`,
  "exit 0",
].join("\n") + "\n";

export interface LauncherPaths {
  /** Absolutna ścieżka node (`N`), np. `/Applications/moduleONE.app/Contents/Helpers/node`. */
  node: string;
  /** Absolutna ścieżka shima (`S`), np. `/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs`. */
  shim: string;
}

function checkPath(name: string, p: unknown): string {
  if (typeof p !== "string" || !p.startsWith("/") || p.includes("\0")) {
    throw new RangeError(`launcher: ścieżka ${name} musi być absolutna i bez NUL (jest: ${JSON.stringify(p)})`);
  }
  return p;
}

/** Treść `<dir>/dock-hook.sh` (§6.2). `node` i `shim` absolutne; wartości przez `shellQuote`
 *  (ścieżki ze spacją albo apostrofem). Ścieżka względna albo z NUL → `RangeError`. */
export function launcherScript(node: string, shim: string): string {
  return `${LAUNCHER_HEADER}N=${shellQuote(checkPath("node", node))}\nS=${shellQuote(checkPath("shim", shim))}\n${LAUNCHER_TAIL}`;
}

/** Słowo w postaci, jaką daje `shellQuote`: znaki bezpieczne albo segmenty `'…'` i `"'"`
 *  (apostrof w ścieżce). Nowa linia może wystąpić tylko wewnątrz `'…'`. */
const QUOTED_WORD = String.raw`(?:'[^']*'|"'"|[A-Za-z0-9_@%+=:,./-])+`;
const ASSIGNMENTS_RE = new RegExp(`^N=(${QUOTED_WORD})\\nS=(${QUOTED_WORD})\\n`);

/** `{node, shim}` z launchera zapisanego przez `launcherScript`; `null`, gdy tekst nie jest
 *  bajt w bajt launcherem dla odczytanych ścieżek (ręczna edycja, inny format, cudzy plik). */
export function parseLauncher(text: string): LauncherPaths | null {
  if (typeof text !== "string" || !text.startsWith(LAUNCHER_HEADER)) return null;
  const m = ASSIGNMENTS_RE.exec(text.slice(LAUNCHER_HEADER.length));
  if (!m) return null;
  const node = shellSplit(m[1]);
  const shim = shellSplit(m[2]);
  if (!node || node.length !== 1 || !shim || shim.length !== 1) return null;
  try {
    if (launcherScript(node[0], shim[0]) !== text) return null;
  } catch {
    return null;
  }
  return { node: node[0], shim: shim[0] };
}
