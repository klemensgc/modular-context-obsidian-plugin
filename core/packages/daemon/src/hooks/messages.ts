/** Zdania wyniku `dockd hooks install|uninstall|status` w dwóch językach.
 *
 *  Pola `summary`, `warnings[].message`, `server.note`, `files[].statusText`, `launcher.statusText` oraz treść
 *  odmów z kroku 2 instalacji to tekst interfejsu: aplikacja pokazuje go wprost. Domyślnie angielski (wersja
 *  publiczna); polski tylko na życzenie (`MC_DOCK_LANG=pl` w CLI, `lang: "pl"` w opcjach).
 *  Kody (`result`, `warnings[].code`, `error.code`) nie zależą od języka — aplikacja decyduje po kodach i po
 *  `files[].changes`, nigdy po treści zdania. Komunikaty niskopoziomowe (dowiązania, I/O, zły JSON) zostają
 *  po polsku; to diagnostyka, nie zdanie ekranu. */

export type HooksLang = "en" | "pl";

/** Język z env: `MC_DOCK_LANG` = `pl`/`pl_PL…` → polski, wszystko inne (w tym brak) → angielski. */
export function hooksLang(env: Readonly<Record<string, string | undefined>> | undefined): HooksLang {
  const v = (env?.MC_DOCK_LANG ?? "").trim().toLowerCase();
  return v === "pl" || v.startsWith("pl_") || v.startsWith("pl-") ? "pl" : "en";
}

function plPlural(n: number, one: string, few: string, many: string): string {
  const tens = n % 100;
  const units = n % 10;
  return n === 1 ? one : units >= 2 && units <= 4 && (tens < 12 || tens > 14) ? few : many;
}

const enPlural = (n: number, one: string, many: string) => (n === 1 ? one : many);

export type ServerStateKey = "ok" | "none" | "old" | "stale" | "unknown";
export type FileStatusKey = "new" | "change" | "unchanged" | "absent" | "delete";
export type LauncherStatusKey = "new" | "change" | "unchanged" | "absent";
export type StatusResultKey = "ok" | "outdated" | "not-installed" | "broken";

/** Zdanie o zatwierdzeniu w Codexie: w `summary` zawsze, gdy plik Codexa się zmienił. */
export const CODEX_APPROVE_EN = "In Codex, approve the hooks once with /hooks.";

export interface HooksMessages {
  already: string;
  nothing: string;
  notInstalled: string;
  counts(c: { claude: number; codex: number | null }): string;
  installed(c: { claude: number; codex: number | null }, codexChanged: boolean, codexTrustInvalidated: boolean): string;
  uninstalled(paths: ReadonlyArray<string>): string;
  ok(c: { claude: number; codex: number | null }): string;
  outdated(planSummary: string): string;
  status: Readonly<Record<StatusResultKey, string>>;
  file: Readonly<Record<FileStatusKey, string>>;
  launcher: Readonly<Record<LauncherStatusKey, string>>;
  server(state: ServerStateKey, port: number): string;
  preview: {
    deleteCreated: string;
    added(n: number, events: string): string;
    replaced(n: number, events: string): string;
    removed(n: number, events: string): string;
    legacy(n: number): string;
    tidy: string;
    kept(n: number): string;
    launcher(statusText: string): string;
  };
  codexSkipped(path: string, why: string): string;
  codexSkippedStatus(path: string): string;
  entriesElsewhere(n: number, path: string, hint: string): string;
  configDir(dir: string, target: string): string;
  legacyOther(path: string, hint: string): string;
  duplicateSet(n: number, path: string, hint: string): string;
  legacyWouldStay(path: string): string;
  oldServer(note: string): string;
  /** Ostrzeżenia `dockd hooks status` (`warnings[].message`). */
  statusWarn: {
    daemonDown(port: number): string;
    shimSilent(unknownSids: number): string;
    claudeMissing: string;
    claudeTooOld(version: string, min: string): string;
    disableAllHooks: string;
    managedPolicy: string;
    legacyPythonShim(path: string): string;
  };
}

const countsText = (c: { claude: number; codex: number | null }) =>
  `Claude: ${c.claude}${c.codex === null ? "" : `, Codex: ${c.codex}`}`;

const EN: HooksMessages = {
  already: "The hooks are already installed. Nothing changed.",
  nothing: "No modularOS hooks to remove. Nothing changed.",
  notInstalled: "The hooks are not installed.",
  counts: countsText,
  installed: (c, codexChanged, trust) =>
    `Hooks installed (${countsText(c)}). Restart running Claude Code sessions to see live status.`
    + (codexChanged ? ` ${CODEX_APPROVE_EN}` : "")
    + (trust ? " The command changed, so Codex asks for approval again." : ""),
  uninstalled: (paths) => `Hooks removed from: ${paths.join(", ")}. The launcher stays. Restart running Claude Code sessions.`,
  ok: (c) => `The hooks are up to date (${countsText(c)}).`,
  outdated: (s) => `The hooks are out of date. ${s}`,
  status: { ok: "up to date", outdated: "out of date", "not-installed": "not installed", broken: "broken" },
  file: { new: "new file", change: "change", unchanged: "no change", absent: "no file", delete: "remove the file the installer created" },
  launcher: { new: "new", change: "changed", unchanged: "up to date", absent: "missing" },
  server: (state, port) => {
    switch (state) {
      case "ok": return `the agents service on port ${port} accepts hooks`;
      case "none": return `nothing listens on port ${port}. The hooks start working once the agents service runs `
        + "(until then Claude Code simply carries on)";
      case "old": return `an old agents service on port ${port} has no hook routes. After installing, questions and plans `
        + "reach the widget only once the service restarts";
      case "stale": return `an older agents service runs on port ${port}. Until it restarts, questions and plans `
        + "stay in the agent's terminal (nothing hangs)";
      case "unknown": return `the service on port ${port} did not confirm its version. If it is older, questions and plans `
        + "stay in the agent's terminal (nothing hangs)";
    }
  },
  preview: {
    deleteCreated: "remove the file the installer created",
    added: (n, ev) => `add ${n} ${enPlural(n, "entry", "entries")}${ev}`,
    replaced: (n, ev) => `update ${n} ${enPlural(n, "entry", "entries")}${ev}`,
    removed: (n, ev) => `remove ${n} ${enPlural(n, "entry", "entries")}${ev}`,
    legacy: (n) => `remove ${n} old MC_DESK_BOARD ${enPlural(n, "entry", "entries")}`,
    tidy: "tidy up the modularOS entries",
    kept: (n) => (n === 1 ? "; your own hook stays unchanged" : `; your ${n} own hooks stay unchanged`),
    launcher: (s) => `launcher: ${s}`,
  },
  codexSkipped: (path, why) => `skipping ${path} (${why})`,
  codexSkippedStatus: (path) => `skipping ${path} (the file cannot be read or is damaged; check with --codex)`,
  entriesElsewhere: (n, path, hint) => `modularOS entries (${n}) stay in ${path}. To remove them: ${hint}`,
  configDir: (dir, target) => `CLAUDE_CONFIG_DIR points to ${dir}, but the hooks go to ${target}. Claude Code started with that variable will not see them`,
  legacyOther: (path, hint) => `an old MC_DESK_BOARD entry is in ${path}. Remove it first: ${hint}`,
  duplicateSet: (n, path, hint) =>
    `modularOS entries (${n}) are also in ${path}, so Claude Code would send every event and decision twice. First run: ${hint}`,
  legacyWouldStay: (path) => `an old MC_DESK_BOARD entry would stay in ${path}`,
  oldServer: (note) => `${note}. Restart the agents service and try again; to install anyway: --force-offline`,
  statusWarn: {
    daemonDown: (port) => `nothing listens on port ${port}, so there are no event counters and no Claude Code version. `
      + "The hooks start working once the agents service runs (until then Claude Code simply carries on)",
    shimSilent: (n) => "SessionStart from the launcher does not arrive: node in the launcher does not start "
      + `(signature, JIT permissions, missing file); since the service started, ${n} new ${enPlural(n, "session", "sessions")} came only over http`,
    claudeMissing: "the agents service did not find Claude Code (or bins.claude = null). Install Claude Code or point to the claude file",
    claudeTooOld: (v, min) => `Claude Code ${v} is older than the required ${min}. Run: claude update`,
    disableAllHooks: "disableAllHooks: true in the Claude Code settings. Claude Code ignores all hooks, including modularOS",
    managedPolicy: "managed Claude Code settings (disableAllHooks or allowManagedHooksOnly) block user hooks, "
      + "so the modularOS hooks will not work",
    legacyPythonShim: (path) => `the hooks use the Python shim (${path}); dockd hooks install switches them to node`,
  }
};

const PL: HooksMessages = {
  already: "Hooki tablicy już zainstalowane — bez zmian.",
  nothing: "Brak wpisów tablicy do usunięcia — bez zmian.",
  notInstalled: "Hooki tablicy nie są zainstalowane.",
  counts: countsText,
  installed: (c, codexChanged, trust) =>
    `Zainstalowano hooki tablicy (${countsText(c)}). Zrestartuj sesje Claude Code; w Codexie zatwierdź hooki przez /hooks.`
    + (trust ? " Zmiana polecenia w Codexie unieważnia wcześniejsze zatwierdzenie." : ""),
  uninstalled: (paths) => `Usunięto hooki tablicy z: ${paths.join(", ")}. Launcher zostaje. Zrestartuj sesje Claude Code.`,
  ok: (c) => `Hooki tablicy aktualne (${countsText(c)}).`,
  outdated: (s) => `Hooki tablicy nieaktualne — ${s}`,
  status: { ok: "aktualne", outdated: "nieaktualne", "not-installed": "niezainstalowane", broken: "uszkodzone" },
  file: { new: "nowy plik", change: "zmiana", unchanged: "bez zmian", absent: "brak pliku", delete: "usunięcie pliku utworzonego przez instalator" },
  launcher: { new: "nowy", change: "zmieniony", unchanged: "aktualny", absent: "brak" },
  server: (state, port) => {
    switch (state) {
      case "ok": return `serwer tablicy na porcie ${port} ma trasy /hook/*`;
      case "none": return `na porcie ${port} nic nie nasłuchuje — hooki zadziałają po starcie demona albo pluginu `
        + "(do tego czasu Claude Code przechodzi fail-open)";
      case "old": return `na porcie ${port} działa serwer bez tras /hook/* (stary kod tablicy) — po instalacji tablica `
        + "przestanie dostawać decyzje do przeładowania pluginu albo startu dockd";
      case "stale": return `na porcie ${port} działa starszy kod tablicy — do przeładowania pluginu albo restartu dockd `
        + "pytania i plany będą tylko w terminalu agenta (bez zawieszeń)";
      case "unknown": return `na porcie ${port} serwer tablicy nie potwierdził wersji (brak odpowiedzi z /api/capabilities) — `
        + "jeśli to starszy kod, pytania i plany będą tylko w terminalu agenta (bez zawieszeń)";
    }
  },
  preview: {
    deleteCreated: "usuniemy plik utworzony przez instalator",
    added: (n, ev) => `dodamy ${n} ${plPlural(n, "wpis", "wpisy", "wpisów")} tablicy${ev}`,
    replaced: (n, ev) => `zmienimy ${n} ${plPlural(n, "wpis", "wpisy", "wpisów")} tablicy${ev}`,
    removed: (n, ev) => `usuniemy ${n} ${plPlural(n, "wpis", "wpisy", "wpisów")} tablicy${ev}`,
    legacy: (n) => `usuniemy ${n} ${plPlural(n, "stary wpis", "stare wpisy", "starych wpisów")} MC_DESK_BOARD`,
    tidy: "uporządkujemy wpisy tablicy",
    kept: (n) => `; ${n} ${plPlural(n, "Twój hook zostaje", "Twoje hooki zostają", "Twoich hooków zostaje")} bez zmian`,
    launcher: (s) => `launcher: ${s}`,
  },
  codexSkipped: (path, why) => `pomijam ${path} (${why})`,
  codexSkippedStatus: (path) => `pomijam ${path} (plik nieczytelny albo uszkodzony; sprawdź: --codex)`,
  entriesElsewhere: (n, path, hint) => `wpisy tablicy (${n}) zostają w ${path} — usuń: ${hint}`,
  configDir: (dir, target) => `CLAUDE_CONFIG_DIR wskazuje ${dir}, a hooki trafiają do ${target} — Claude Code z tą zmienną ich nie zobaczy`,
  legacyOther: (path, hint) => `stary wpis MC_DESK_BOARD w ${path} — najpierw usuń go: ${hint}`,
  duplicateSet: (n, path, hint) =>
    `wpisy MC_DOCK=2 (${n}) także w ${path} — Claude Code wysłałby zdarzenia i decyzje dwa razy; najpierw: ${hint}`,
  legacyWouldStay: (path) => `stary wpis MC_DESK_BOARD zostałby w ${path}`,
  oldServer: (note) => `${note}. Przeładuj plugin (albo uruchom dockd) i powtórz; wymuszenie: --force-offline`,
  statusWarn: {
    daemonDown: (port) => `demon tablicy nie odpowiada na porcie ${port} — brak liczników zdarzeń i wersji Claude Code; `
      + "hooki zadziałają po jego starcie (do tego czasu Claude Code przechodzi fail-open)",
    shimSilent: (n) => "SessionStart z shima nie dociera — node z launchera się nie uruchamia "
      + `(podpis, uprawnienia JIT, brak pliku); od startu demona ${n} nowych sesji tylko przez http`,
    claudeMissing: "demon nie znalazł Claude Code (albo bins.claude = null) — zainstaluj Claude Code albo wskaż plik claude",
    claudeTooOld: (v, min) => `Claude Code ${v} jest starszy niż wymagany ${min} — uruchom: claude update`,
    disableAllHooks: "disableAllHooks: true w ustawieniach Claude Code — Claude Code ignoruje wszystkie hooki, także tablicy",
    managedPolicy: "ustawienia zarządzane Claude Code (disableAllHooks albo allowManagedHooksOnly) "
      + "blokują hooki użytkownika — hooki tablicy nie zadziałają",
    legacyPythonShim: (path) => `hooki używają shima Pythona (${path}) — dockd hooks install przełączy je na node`,
  }
};

export function messages(lang: HooksLang | null | undefined): HooksMessages {
  return lang === "pl" ? PL : EN;
}
