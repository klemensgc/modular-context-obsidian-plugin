/** Tabele hooków tablicy agentów — jedyne źródło w TS, 1:1 z `hooks/install-dock-hooks.py`
 *  (stałe IH:48-56, `CLAUDE_TABLE` IH:62-76, `CODEX_EVENTS` IH:78, `shim_command` IH:135,
 *  `http_hook` IH:140, `claude_groups` IH:156, `codex_groups` IH:170). Czyste dane i funkcje, bez I/O.
 *
 *  Rozpoznawanie „naszych” wpisów (instalator, doctor): command zaczynający się od `MC_DOCK=2 `
 *  (stary: `MC_DESK_BOARD=1 `) albo http na `http://127.0.0.1:<port>/hook/…` z nagłówkiem
 *  `X-MC-Dock-Install: 2`. Kolejność kluczy obiektów = kolejność wstawienia, jak w Pythonie
 *  (http: type,url,timeout,headers,allowedEnvVars; command Claude: type,command,async,timeout;
 *  command Codex: type,command,timeout,async; grupa: matcher,hooks) — od niej zależą bajty
 *  zapisanych plików ustawień.
 *
 *  Polecenie shima (D5 v2 §6, K0-01): `MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe --agent <a>
 *  --port <p>` — ten sam kształt argv co dziś z Pythonem (3 tokeny + 5 ogona, `specDiff` w
 *  `hooks-check.ts`). */
import { shellQuote } from "./shell";

export const LEGACY_MARKER = "MC_DESK_BOARD=1 ";
export const MARKER = "MC_DOCK=2 ";
export const INSTALL_HEADER = "X-MC-Dock-Install";
export const INSTALL_VERSION = "2";
/** Prefiks adresu naszego wpisu http (port dowolny — zmiana portu sprząta poprzedni zestaw); IH `HTTP_URL_RE`. */
export const HTTP_URL_PREFIX_RE = /^http:\/\/127\.0\.0\.1:\d+\/hook\//;
/** Zmienne środowiska przekazywane przez wpisy http (`allowedEnvVars`, nagłówki X-MC-Term*). */
export const ENV_VARS: ReadonlyArray<string> = Object.freeze(["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"]);
/** Najstarsza wersja Claude Code, na której sprawdzono tabelę (decyzje przez PermissionRequest, S0). */
export const MIN_CLAUDE = "2.1.303";
/** Interpreter launchera w poleceniu shima (launcher ma 0600 i jest argumentem `sh`, bez bitu `x`). */
export const LAUNCHER_SH = "/bin/sh";

/** Trasa wpisu: http `/hook/<trasa>` albo `"command"` (shim; w Pythonie `None`). */
export type HookRoute = "decide" | "observe" | "observe-lite" | "command";
/** Wzorzec wpisu: zdarzenie, matcher grupy (null = bez klucza), trasa, timeout s. `wait` (tylko wpis command):
 *  hook synchroniczny (bez `async`), polecenie shima z `--wait` — agent czeka na wynik shima. */
export interface HookSpec {
  readonly event: string; readonly matcher: string | null; readonly route: HookRoute; readonly timeout: number;
  readonly wait?: true;
}
/** Wiersz tabeli jak krotka w Pythonie: (zdarzenie, matcher albo null, trasa, timeout s); obiekt zamrożony.
 *  Klucz `wait` tylko przy wpisie czekającym. */
export const hookSpec = (event: string, matcher: string | null, route: HookRoute, timeout: number, wait = false): HookSpec =>
  Object.freeze({ event, matcher, route, timeout, ...(wait ? { wait: true as const } : {}) });

/** Tabela Claude Code. SessionStart idzie przez shim (Claude 2.1.30x pomija hooki http dla SessionStart
 *  i Setup). Decyzje (zgody, AskUserQuestion, ExitPlanMode) wyłącznie przez PermissionRequest: trzymany
 *  hook nie ukrywa okna w terminalu (Claude Code 2.1.303), PreToolUse trzymany — ukrywał (S0: stary wpis
 *  PreToolUse instalator usuwa). UserPromptSubmit jest wpisem http `observe` (historia rutyn, spec D2). */
export const CLAUDE_TABLE: ReadonlyArray<HookSpec> = Object.freeze([
  hookSpec("PermissionRequest", "*", "decide", 620),
  hookSpec("SessionStart", "startup|resume|clear|compact|fork", "command", 5),
  hookSpec("UserPromptSubmit", null, "observe", 5),
  hookSpec("Stop", null, "observe", 5),
  hookSpec("StopFailure", null, "observe", 5),
  hookSpec("SubagentStart", null, "observe", 5),
  hookSpec("SubagentStop", null, "observe", 5),
  hookSpec("PreCompact", null, "observe", 5),
  hookSpec("PostCompact", null, "observe", 5),
  hookSpec("SessionEnd", null, "observe", 1),
  hookSpec("Notification", "permission_prompt|idle_prompt|agent_needs_input|agent_completed", "observe", 5),
  hookSpec("PostToolUse", "*", "observe-lite", 5),
  hookSpec("PostToolUseFailure", "*", "observe-lite", 5),
]);

/** Codex: tylko command (brak typu http), async, timeout 5 s; matcher wyłącznie dla PermissionRequest.
 *  Wyjątek: PermissionRequest jest synchroniczny (`--wait`, limit CODEX_WAIT_TIMEOUT): Codex czeka na wynik
 *  shima i przyjmuje z niego decyzję allow/deny (sprawdzone na codex-cli 0.171.0); bez decyzji pyta w terminalu. */
/** Ogon polecenia wpisu czekającego. Launcher (wspólny z Claude Code) wycisza stdout node, więc shim pisze decyzję
 *  na deskryptor 3, który powłoka Codexa łączy ze stdout haka (`3>&1`); launcher zostaje bez zmian. */
export const WAIT_SUFFIX = " --wait 3>&1";
export const CODEX_EVENTS = Object.freeze(["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "PermissionRequest"] as const);
export type CodexEvent = (typeof CODEX_EVENTS)[number];
export const CODEX_TIMEOUT = 5;
/** Limit synchronicznego PermissionRequest Codexa (s). Shim kończy czekanie wcześniej (`WAIT_MS` w dock-hook.ts),
 *  a usługa oddaje decyzję jeszcze wcześniej (`CODEX_HOLD_MS` w hook-intake.ts). */
export const CODEX_WAIT_TIMEOUT = 45;
/** Wzorce wpisów Codexa w postaci `HookSpec` (do porównań w doctorze). */
export const CODEX_TABLE: ReadonlyArray<HookSpec> = Object.freeze(CODEX_EVENTS.map((event) =>
  event === "PermissionRequest"
    ? hookSpec(event, "*", "command", CODEX_WAIT_TIMEOUT, true)
    : hookSpec(event, null, "command", CODEX_TIMEOUT)));

export type HttpHook = {
  type: "http"; url: string; timeout: number;
  headers: Record<string, string>; allowedEnvVars: string[];
};
/** Wpis command: obserwujący (`async: true`) albo czekający (bez `async`, Codex PermissionRequest). */
export type CommandHook = { type: "command"; command: string; async: true; timeout: number }
  | { type: "command"; command: string; timeout: number };
export type HookEntry = HttpHook | CommandHook;
/** Grupa hooków zdarzenia; `matcher` tylko gdy wzorzec go ma (klucz pierwszy, jak w Pythonie). */
export type HookGroup = { matcher?: string; hooks: HookEntry[] };
/** Para (zdarzenie, grupa) w kolejności tabeli — wejście planu pliku (IH `install_groups`). */
export type InstallGroup = [event: string, group: HookGroup];
export type HookAgent = "claude" | "codex";

/** Wpis http instalatora (IH `http_hook`). */
export function httpHook(port: number, route: string, timeout: number): HttpHook {
  return {
    type: "http",
    url: `http://127.0.0.1:${port}/hook/${route}`,
    timeout,
    headers: {
      "X-MC-Dock": "1",
      [INSTALL_HEADER]: INSTALL_VERSION,
      "X-MC-Terminal": "$MC_TERMINAL_ID",
      "X-MC-Term-Session": "$TERM_SESSION_ID",
      "X-MC-Term-Program": "$TERM_PROGRAM",
    },
    allowedEnvVars: [...ENV_VARS],
  };
}

/** Polecenie shima przez launcher (IH `shim_command`, z `/bin/sh <launcher>` zamiast `<python> <dock-hook.py>`). */
export function shimCommand(launcher: string, agent: HookAgent, port: number): string {
  return `${MARKER}${LAUNCHER_SH} ${shellQuote(launcher)} --observe --agent ${agent} --port ${port}`;
}

function group(matcher: string | null, hook: HookEntry): HookGroup {
  return matcher !== null ? { matcher, hooks: [hook] } : { hooks: [hook] };
}

/** Grupy Claude Code w kolejności tabeli (IH `claude_groups`). `table` podmieniają tylko testy migracji
 *  (tabela sprzed S0 z PreToolUse). Każde wywołanie zwraca nowe obiekty. */
export function claudeGroups(port: number, launcher: string, table: ReadonlyArray<HookSpec> = CLAUDE_TABLE): InstallGroup[] {
  return table.map((s): InstallGroup => {
    const hook: HookEntry = s.route === "command"
      ? { type: "command", command: shimCommand(launcher, "claude", port), async: true, timeout: s.timeout }
      : httpHook(port, s.route, s.timeout);
    return [s.event, group(s.matcher, hook)];
  });
}

/** Grupy Codexa w kolejności `CODEX_EVENTS` (IH `codex_groups`); jedno polecenie dla wszystkich zdarzeń, wpis
 *  czekający (PermissionRequest) z `--wait 3>&1` i bez `async`. */
export function codexGroups(port: number, launcher: string): InstallGroup[] {
  const command = shimCommand(launcher, "codex", port);
  return CODEX_TABLE.map((s): InstallGroup =>
    [s.event, group(s.matcher, s.wait
      ? { type: "command", command: `${command}${WAIT_SUFFIX}`, timeout: s.timeout }
      : { type: "command", command, timeout: s.timeout, async: true })]);
}
