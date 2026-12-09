/** Node w launcherze hooków i tryb bundla `dockd.cjs` (spec D5 v2 D5-05, D5-18, §2.1, §6.2; K0-01, K0-02,
 *  K0-15a). Używane przez `dockd hooks` (`src/hooks/cli.ts`), `dockd install` (`src/main.ts`: node w pliście
 *  LaunchAgenta, odmowa w bundlu aplikacji, ścieżka shima `<dir>/daemon/dock-hook.cjs`) i `dockd doctor`
 *  (`src/doctor.ts`: linia INFO `nodePath`).
 *
 *  - `resolveHookNode`: `--node <abs>` > (poza trybem bundla) `nodePath` z `<dir>/settings.json` > w trybie bundla
 *    `process.execPath` bez zmian (node z `Contents/Helpers`), poza nim `stableNodePath(process.execPath)`
 *    (`launchd.ts`: dowiązanie Homebrew zamiast ścieżki z Cellar, bez `realpath` wyniku). Aplikacja zawsze
 *    podaje `--node <app>/Contents/Helpers/node` (K0-01), więc nie dziedziczy `nodePath` z instalacji
 *    deweloperskiej.
 *  - `readNodePathSetting`: `nodePath` z `<dir>/settings.json` tylko do odczytu (bez `SettingsStore.init()`),
 *    więc `dockd install --dry-run` i doctor niczego nie zmieniają i działają bez demona.
 *  - `locateDockd`: shim `S` = `dock-hook.cjs` obok uruchomionego `dockd.cjs` (bez `realpath`, zostaje stabilna
 *    ścieżka `/Applications/…`); tryb bundla = `dirname(realpath(dockd.cjs))` pasuje do
 *    `^(.+\.app)/Contents/Resources/daemon$`.
 *  - `appLocationProblem`: w trybie bundla `hooks install` wymaga, by `realpath` katalogu aplikacji i
 *    `realpath(--node)` (bez flagi: `process.execPath`) leżały w `/Applications/` albo `<HOME>/Applications/`
 *    i nie w `…/AppTranslocation/…` (DMG, translokacja: launcher wskazałby ścieżkę, która zniknie). Zwolnienie
 *    `MC_DOCK_DEV=1` (K0-15a: testy aplikacji z `apps/macos/dist/`) sprawdza wołający (`devMode`).
 *  Bez `*Sync` i bez spawnów (zapadka `sync-spawn.test.ts`). */
import { readFile, realpath as fsRealpath } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { stableNodePath } from "./launchd";

export type Realpath = (p: string) => Promise<string>;

/** Nazwa shima Node obok `dockd.cjs` (K0-05: `Contents/Resources/daemon/{dockd.cjs,dock-hook.cjs}`). */
export const SHIM_FILE = "dock-hook.cjs";
/** Katalog demona w bundlu aplikacji (po `realpath`). */
export const BUNDLE_DAEMON_RE = /^(.+\.app)\/Contents\/Resources\/daemon$/;
/** Dozwolone miejsca aplikacji (K0-02): `/Applications/` i `<HOME>/Applications/`. */
export const APPLICATIONS = "Applications";
export const TRANSLOCATION = "/AppTranslocation/";

const isAbs = (p: unknown): p is string => typeof p === "string" && p.startsWith("/") && !p.includes("\0");

export interface ResolveHookNodeInput {
  /** `--node <abs>`: wygrywa zawsze (walidację ścieżki robi wołający). */
  flag?: string | null;
  /** `nodePath` z `<dir>/settings.json` (sekcja CLI, K0-13a); pomijany w trybie bundla. */
  nodePath?: string | null;
  /** `process.execPath`. */
  execPath: string;
  /** Tryb bundla: bez `--node` = `execPath` bez zmian. */
  bundle?: boolean;
  realpath?: Realpath;
}

/** Ścieżka node `N` w launcherze `<dir>/dock-hook.sh` (D5-05). */
export async function resolveHookNode(input: ResolveHookNodeInput): Promise<string> {
  if (input.flag) return input.flag;
  if (input.bundle) return input.execPath;
  if (isAbs(input.nodePath)) return input.nodePath;
  return input.realpath ? stableNodePath(input.execPath, input.realpath) : stableNodePath(input.execPath);
}

/** `nodePath` z pliku ustawień demona — tylko odczyt (bez `SettingsStore.init()`, który przemianowuje
 *  uszkodzony plik): brak pliku, zły JSON, brak klucza albo wartość nieabsolutna → `null`. */
export async function readNodePathSetting(settingsFile: string): Promise<string | null> {
  let data: unknown;
  try { data = JSON.parse(await readFile(settingsFile, "utf8")); } catch { return null; }
  if (typeof data !== "object" || data === null || Array.isArray(data)) return null;
  const value = (data as Record<string, unknown>).nodePath;
  return isAbs(value) ? value : null;
}

export interface DockdLocation {
  /** Ścieżka uruchomionego `dockd.cjs` (`process.argv[1]`). */
  script: string;
  /** `S`: `dock-hook.cjs` w katalogu `script` (bez `realpath`). */
  shim: string;
  /** Tryb bundla: `realpath` katalogu `…/X.app`; poza bundlem `null`. */
  bundleApp: string | null;
}

/** Shim obok `dockd.cjs` i wykrycie trybu bundla (§2.1). Nieistniejący `script` (testy w procesie) → `realpath`
 *  pada, wtedy wzorzec bundla sprawdzany na ścieżce bez rozwiązywania dowiązań. */
export async function locateDockd(script: string, realpath: Realpath = fsRealpath): Promise<DockdLocation> {
  const shim = join(dirname(script), SHIM_FILE);
  let real = script;
  try { real = await realpath(script); } catch { /* zostaje ścieżka bez realpath */ }
  const m = BUNDLE_DAEMON_RE.exec(dirname(real));
  return { script, shim, bundleApp: m ? m[1] : null };
}

/** `MC_DOCK_DEV=1`: tryb deweloperski zwalnia z wymogu miejsca aplikacji (K0-15a). */
export function devMode(env: Readonly<Record<string, string | undefined>>): boolean {
  return env.MC_DOCK_DEV === "1";
}

async function realOr(p: string, realpath: Realpath): Promise<string> {
  try { return await realpath(p); } catch { return p; }
}

/** Prefiksy dozwolonych miejsc: `/Applications/`, `<HOME>/Applications/` i to samo po `realpath(HOME)`. */
export async function allowedAppRoots(home: string, realpath: Realpath = fsRealpath): Promise<string[]> {
  const roots = [`/${APPLICATIONS}/`];
  const h = home.replace(/\/+$/, "");
  for (const base of [h, await realOr(h, realpath)]) {
    if (!base) continue;
    const root = `${base}/${APPLICATIONS}/`;
    if (!roots.includes(root)) roots.push(root);
  }
  return roots;
}

export interface AppLocationInput {
  /** `realpath` katalogu aplikacji (`DockdLocation.bundleApp`). */
  app: string;
  /** `N` (po `resolveHookNode`); sprawdzany po `realpath` (nieistniejący: ścieżka jak podana). */
  node: string;
  home: string;
  realpath?: Realpath;
}

/** Opis problemu z miejscem aplikacji albo node (D5-18, K0-02); `null` = w porządku. */
export async function appLocationProblem(input: AppLocationInput): Promise<string | null> {
  const realpath = input.realpath ?? fsRealpath;
  const roots = await allowedAppRoots(input.home, realpath);
  const inside = (p: string) => roots.some((r) => p.startsWith(r)) && !p.includes(TRANSLOCATION);
  const app = await realOr(input.app, realpath);
  if (!inside(`${app}/`)) return `aplikacja ${basename(app)} leży poza folderem Aplikacje: ${app}`;
  const node = await realOr(input.node, realpath);
  if (!inside(node)) return `node dla hooków leży poza folderem Aplikacje: ${node}`;
  return null;
}
