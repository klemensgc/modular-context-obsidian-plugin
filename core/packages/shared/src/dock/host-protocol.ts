/** Protokół host ↔ rdzeń tablicy agentów (krok 8).
 *  Rdzeń (DockCore w @mc/daemon) składa wiersze tablicy z faktów, które host
 *  terminali (plugin Obsidiana, apka Electron) zgłasza o swoich terminalach, i
 *  zleca hostowi tylko to, co host sam umie sprawdzić i wykonać: wpisanie tekstu,
 *  Enter, fokus, wznowienie i podłączenie sesji. W trybie embedded (krok 8)
 *  rdzeń woła TerminalHost bezpośrednio; w trybie daemon (krok 9) te same operacje idą
 *  gniazdem ~/.modular-context/dock/host.sock jako ramki NDJSON (niżej: HostFrame/DaemonFrame).
 *  Trzeci rodzaj hosta, `moduleone` (moduleONE.app, K0-04a), nie ma terminali: demon pod aplikacją
 *  (`MC_DOCK_SUPERVISOR=stdin`) zleca mu wyłącznie AppleScript (polecenie `osa`, spec D5 v2 §9.2),
 *  bo zgoda Automatyzacji należy do podpisanej aplikacji, nie do gołego node.
 *  Czyste typy i stałe — bez importów node:*. */

/** Możliwości hosta negocjowane w hello (K0-67, WP-NOC K.6): `spawn` = nowy terminal z agentem w zadanym
 *  folderze, `keys` = klawisz sterujący (Esc) do terminala. Brak = stary host: demon nie trasuje do niego
 *  tych operacji, a tablica nie pokazuje przycisków, których żaden host nie obsłuży. */
export type HostCap = "spawn" | "keys";
export const HOST_CAPS: readonly HostCap[] = ["spawn", "keys"];

/** Pierwsza wiadomość hosta po połączeniu z rdzeniem. */
export interface HostHello {
  /** Stabilny identyfikator instancji hosta (np. okna Obsidiana / apki). */
  hostId: string;
  /** Rodzaj hosta. `moduleone` = moduleONE.app: bez terminali (fakty zawsze puste), przyjmuje tylko
   *  `osa`; operacje terminali (lines, type, submit, focus, resume, attach) nie są do niego trasowane. */
  app: "obsidian" | "app" | "moduleone";
  /** PID procesu hosta. */
  pid: number;
  /** Katalog vaulta (domyślny cwd terminali); null, gdy host go nie ma. */
  vaultPath: string | null;
  /** Znacznik instancji (ten sam co w termId); w trybie daemon wymagany w ramce hello. */
  instanceId?: string;
  /** Możliwości (K.6); demon zostawia znane wartości, resztę ignoruje. */
  caps?: HostCap[];
}

/** Stan AgentTrackera hosta dla jednego terminala. */
export interface HostTrackerFact {
  status: "working" | "to-review" | "dismissed" | "waiting";
  reason: string | null;
  lastActivityAt: number;
  stateChangedAt: number;
}

/** Migawka jednego żywego terminala hosta, z której rdzeń składa wiersz tablicy. */
export interface HostTerminalFact {
  /** Stabilny uchwyt operacji = MC_TERMINAL_ID: "obsidian:<instance>:<viewNo>:<termNo>" | "app:<instance>:<id>".
   *  <instance> to losowy znacznik załadowania hosta — liczniki widoków i sesji wracają po restarcie
   *  i są niezależne w każdym oknie vaulta, więc bez niego identyfikatory by się powtarzały. */
  termId: string;
  /** Pozycja TERAZ: view.index = indeks liścia w getLeavesOfType (0-based), view.count = liczba liści. */
  view: { index: number; count: number };
  /** termNo = session.id; index = 1-based pozycja wśród żywych w widoku; count = liczba żywych. */
  slot: { termNo: number; index: number; count: number };
  /** session.process.pid (helper PTY). */
  ptyPid: number | null;
  stdinWritable: boolean;
  /** session.cwd */
  cwd: string | null;
  name: string;
  /** Nazwa nadana przez użytkownika (_autoNameLocked), ale nie nazwa od skilla. */
  nameLocked: boolean;
  skill: string | null;
  /** Zaufany SVG z zestawu glifów hosta (nigdy treść użytkownika). */
  glyphSvg: string;
  /** session === view.activeSession */
  active: boolean;
  focused?: boolean;
  lastStdoutAt: number;
  /** Ostatnia sensowna linia ekranu (dockLastLine). */
  lastLine: string;
  tracker: HostTrackerFact | null;
  /** claudeSessionId ?? sesja podłączona z tablicy (claude attach). */
  boundSessionId: string | null;
  /** Rewizja wejścia użytkownika (_dockInputRevision) — rośnie przy każdym klawiszu. */
  inputRev: number;
  /** Edytor Claude jest pusty i jednowierszowy: hasSingleLineClaudeInput(buffer, ""). */
  editorEmpty: boolean;
  /** Host jest w trakcie typeText/submit na tym terminalu. */
  sending: boolean;
  /** view.aiProvider */
  provider: "claude" | "codex";
  /** Początek pola `where` wiersza („Obsidian 2", „App #2"). Ustawia WYŁĄCZNIE HostRegistry demona;
   *  sanitizeFact usuwa go z faktów przychodzących od hosta. Brak = dzisiejsze wyrażenie rdzenia. */
  wherePrefix?: string;
  /** Znacznik projektu (`p_`/`g_` + 8 hex), gdy terminal uruchomiono w projekcie (spawn z tablicy albo modal
   *  pluginu); przeżywa przeładowanie widoku. sanitizeFact przepuszcza wyłącznie ANY_PROJECT_ID_RE. */
  projectId?: string | null;
  /** Tab panelu pluginu, w którym leży terminal (14.11, kontrakt tabów widgetu): `main` albo `t_` + 8 znaków
   *  [0-9a-z]. Brak = stary plugin (demon nie wystawia wtedy `tabs` w GET /api/agents). */
  tabId?: string;
  /** Nazwa taba przycięta przez plugin do 15 punktów kodowych (z „…”); demon ucina dłuższą. */
  tabName?: string;
  /** Pozycja taba w rzędzie widoku (0-based). */
  tabOrder?: number;
  /** Host tego terminala jest chwilowo rozłączony, a fakt to jego ostatnia migawka (karencja HOST_TIMING.graceMs).
   *  Ustawia WYŁĄCZNIE HostRegistry demona; sanitizeFact nie przepuszcza go od hosta. */
  reconnecting?: boolean;
}

/** nudge i retry: jednowierszowy tekst ≤ NUDGE_MAX_CHARS; commander: wklejka (bracketed paste). */
export type HostSendMode = "nudge" | "retry" | "commander";
/** Agent w terminalu, którego pole host sprawdza przy wysyłce; brak = Claude Code. */
export type HostAgent = "codex";

/** Powody odmowy hosta przy wysyłce. */
export type HostRefusal = "gone" | "busy" | "not-ready" | "changed" | "cancelled" | "write-failed" | "bad-text";

/** Wynik otwarcia nowego terminala (resume / attach). 404 przy attach = brak widoku terminali. */
export type HostOpenResult =
  | { ok: true; termId: string; view: { index: number }; slot: { termNo: number; index: number } }
  | { ok: false; status: 404 | 409 | 500; error: string };

/** Host terminali widziany przez rdzeń. */
export interface TerminalHost {
  readonly hello: HostHello;
  /** Możliwości hosta (K.6); brak = żadnych nowych operacji. */
  readonly caps?: HostCap[];
  /** Migawka. Embedded: liczona na żądanie (sync). Zdalnie: ostatni push hosta. */
  terminals(): HostTerminalFact[];
  terminal(termId: string): HostTerminalFact | null;
  /** Niepuste linie z ostatnich 50 wierszy bufora, od NAJSTARSZEJ do najnowszej. */
  readRecentLines(termId: string, n: number): Promise<string[]>;
  /** Faza 1: host-ready("") → zapis tekstu (commander: bracketed paste) → echo 150 ms. `agent: "codex"`: host-ready
   *  sprawdza pole Codex CLI (`hasCodexInput`) zamiast edytora Claude Code — także przed Enterem. */
  typeText(req: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; agent?: HostAgent }):
    Promise<{ ok: true; token: string } | { ok: false; reason: HostRefusal }>;
  /** Faza 2: host-ready(text) → "\r". Nigdy nie kasuje wpisanego tekstu. deadline = termin demona
   *  (HostCmdArgs.submit) — host z asynchroniczną weryfikacją (apka) sprawdza go tuż przed "\r". */
  submit(termId: string, token: string, deadline?: number): Promise<{ ok: boolean; reason?: HostRefusal }>;
  /** Zwalnia blokadę wysyłki bez Entera (tekst zostaje w edytorze). */
  release(termId: string, token: string): void;
  /** Rozstrzyga oczekujące echo jako cancelled (stopDock). */
  cancelPending(): void;
  /** Dismiss to-review + revealLeaf + switchTo + bringAppToFront. */
  focus(termId: string): Promise<"focused" | "gone">;
  openResume(req: { sessionId: string; cwd: string; title?: string }): Promise<HostOpenResult>;
  openAttach(req: { sessionId: string; shortId: string; name: string }): Promise<HostOpenResult>;
  /** Nowy terminal z agentem w `cwd` (K.6): bez trybu auto, polecenie składane po stronie hosta z pól,
   *  znaki sterujące w prompt/name → 409 bad-text, claudeSessionId = sessionId, znacznik projectId na sesji. */
  openSpawn?(req: HostCmdArgs["spawn"]): Promise<HostOpenResult>;
  /** Klawisz do stdin PTY (K.6): "esc" = "\x1b"; wysyłka w toku → busy, brak terminala → gone. */
  sendKey?(req: HostCmdArgs["keys"]): Promise<HostCmdValue["keys"]>;
  /** Na krok 9 (push faktów). */
  onChange?(cb: () => void): () => void;
}

// ── Protokół gniazda host.sock (krok 9) ─────────────────────────────────────

/** Wersja protokołu gniazda; inna w hello = rozłączenie z ramką error{protocol}. */
export const HOST_PROTOCOL = 1;
/** Limit jednej linii NDJSON (bajty); dłuższa = rozłączenie (error{line-too-long}). */
export const HOST_LINE_MAX_BYTES = 1024 * 1024;
/** Zegary protokołu (ms).
 *  - `idleMs` — cisza hosta bez keepalive (stary plugin, apka moduleONE w Swifcie): rozłączenie jak dotąd.
 *  - `pingMs`, `keepaliveIdleMs` (HOST-IDLE, 14.11) — host, który w hello zgłosił `keepalive: HOST_KEEPALIVE`,
 *    dostaje od demona `ping` co `pingMs` i odpowiada `pong` prosto z obsługi danych gniazda (bez timera).
 *    Demon rozłącza go dopiero po `keepaliveIdleMs` ciszy (6 pingów bez odpowiedzi). Powód: w Obsidianie w tle
 *    Chromium dławi timery wtyczki (heartbeat faktów co 5 s), a obsługa danych gniazda dalej działa.
 *  - `graceMs` — karencja rejestru demona po zerwaniu hosta terminali: jego fakty (wiersze p:…) zostają
 *    z `reconnecting`, a ponowne hello tego samego hosta podejmuje je bez zmiany id wierszy. */
export const HOST_TIMING = {
  helloMs: 2000, welcomeMs: 3000, heartbeatMs: 5000, idleMs: 15000, factsMinMs: 250, factsDiffMs: 1000, deadlineMarginMs: 100,
  pingMs: 5000, keepaliveIdleMs: 30000, graceMs: 10000,
} as const;
/** Wersja keepalive (pole `keepalive` w hello i welcome): 1 = demon pinguje, host odpowiada `pong` z tym samym `n`. */
export const HOST_KEEPALIVE = 1;
/** Limity czasu RPC demon → host (ms); release i cancel są fire-and-forget. */
/** `app.*` (kontrakt N17, core/packages/shared/agent/CONTRACT.md §7): odczyt, zmiana, ekran i dziennik w aplikacji.
 *  `app.do` czeka na kliknięcie pytania aplikacji (120 s) z marginesem: 135 s. */
export const HOST_RPC_TIMEOUT_MS = { lines: 1000, type: 3000, submit: 2000, focus: 3000, resume: 5000, attach: 5000, osa: 6000, spawn: 5000, keys: 1000,
  "app.read": 3000, "app.do": 135000, "app.show": 5000, "app.log": 3000 } as const;
/** Limity polecenia `osa` sprawdzane po obu stronach (demon przed wysłaniem, host przed uruchomieniem
 *  `/usr/bin/osascript`): liczba elementów argv, łączny rozmiar argv w bajtach UTF-8, limit czasu (ms).
 *  Limit RPC `osa` (6 s) pokrywa najdłuższy limit demona (5 s) + margines; dłuższe `timeoutMs`
 *  wydłużają oczekiwanie demona o nadwyżkę ponad 5 s. */
export const HOST_OSA_LIMITS = { maxArgs: 64, maxBytes: 64 * 1024, maxTimeoutMs: 10_000 } as const;

/** host → demon: pierwsza ramka połączenia. */
export interface HostHelloFrame extends HostHello {
  t: "hello";
  protocol: number;
  /** Zawartość pliku host.token (0600). */
  token: string;
  instanceId: string;
  /** Absolutny <vault>/<manifest.dir> — jednorazowy import dock-judge.json. */
  pluginDir?: string;
  /** Klucze dock* z data.json pluginu (zasianie settings.json demona). */
  settingsSeed?: Record<string, unknown>;
  /** HOST_KEEPALIVE = host odpowiada na `ping` demona ramką `pong`. Brak = stary host (bez pingów, `idleMs`). */
  keepalive?: number;
}
/** host → demon: migawka terminali (na zmianę i jako heartbeat). */
export interface HostFactsFrame { t: "facts"; seq: number; terminals: HostTerminalFact[] }
/** host → demon: wynik polecenia. Odmowy hosta jadą w value (ok:true); ok:false = wyjątek hosta. */
export type HostResultFrame =
  | { t: "result"; reqId: string; ok: true; value: unknown }
  | { t: "result"; reqId: string; ok: false; error: string };
/** host → demon: odpowiedź na `ping` (to samo `n`), wysyłana od razu z obsługi danych gniazda. */
export interface HostPongFrame { t: "pong"; n: number }
export type HostFrame = HostHelloFrame | HostFactsFrame | HostResultFrame | HostPongFrame;

/** demon → host: przyjęcie hello. */
export interface DaemonWelcomeFrame {
  t: "welcome"; protocol: number; daemonInstanceId: string; httpPort: number;
  /** HOST_KEEPALIVE, gdy host zgłosił keepalive: demon będzie go pingował co HOST_TIMING.pingMs. */
  keepalive?: number;
}
/** demon → host: sygnał życia (tylko do hosta z keepalive); host odpowiada `pong` z tym samym `n`. */
export interface DaemonPingFrame { t: "ping"; n: number }
/** demon → host: powód rozłączenia. */
export interface DaemonErrorFrame { t: "error"; code: "protocol" | "token" | "hello" | "pid" | "line-too-long" | "replaced" | "idle" | "too-many" }
/** Argumenty poleceń demon → host. */
export interface HostCmdArgs {
  lines: { termId: string; n: number };
  /** deadline (type, submit): Date.now() demona + limit RPC. Host odrzuca polecenie jako cancelled,
   *  gdy zostało mniej niż HOST_TIMING.deadlineMarginMs — rdzeń już się poddał, więc spóźniony tekst
   *  albo Enter rozjechałby się z tym, co zobaczyła Glauka (ten sam zegar maszyny). */
  type: { termId: string; text: string; mode: HostSendMode; inputRev: number; ptyPid: number; deadline?: number; agent?: HostAgent };
  submit: { termId: string; token: string; deadline?: number };
  /** fire-and-forget */
  release: { termId: string; token: string };
  /** fire-and-forget (TerminalHost.cancelPending) */
  cancel: Record<string, never>;
  focus: { termId: string };
  resume: { sessionId: string; cwd: string; title?: string };
  attach: { sessionId: string; shortId: string; name: string };
  /** Tylko do hosta `moduleone`. argv = dokładnie argv `osascript` z `osaArgs(script, argv)` demona:
   *  pary `-e <linia skryptu>`, potem opcjonalnie `--` i dane (nigdy plik skryptu ani `-l`).
   *  Host uruchamia `/usr/bin/osascript` z tym argv i limitem `timeoutMs` (SIGKILL). */
  osa: { argv: string[]; timeoutMs: number };
  /** Tylko do hosta z caps `spawn` (K.6). Polecenie (`claude --session-id <sid> [-n '<name>'] '<prompt>'` albo
   *  `codex '<prompt>'`) host składa sam z tych pól, zawsze bez pomijania uprawnień. `permissionMode` (tylko `auto`,
   *  tylko claude, tylko sesja w folderze przewodnika; pole jest wtedy jedynym nowym kluczem) = host dokłada
   *  `--permission-mode auto`. Host, który pola nie zna, pomija je i uruchamia sesję w trybie zwykłym. */
  spawn: { spawnId: string; cwd: string; provider: "claude" | "codex"; sessionId: string | null;
    prompt: string | null; name: string; projectId: string; permissionMode?: "auto" };
  /** Tylko do hosta z caps `keys` (K.6). */
  keys: { termId: string; key: "esc" };
  /** Tylko do hosta `moduleone` o pid nadzorcy (N17). Wartości `secret` aplikacja zwraca jako `set` / `not set`.
   *  `from` (z pełną sesją wołającego) jedzie wyłącznie w osobnym odczycie kluczy `session.*`; odczyt bez `from` nie
   *  zawiera takich kluczy, więc aplikacja sprzed `session.*` czyta go jak dotąd. */
  "app.read": { keys: string[]; from?: HostAppCaller };
  /** Paczka zmian od polecenia `modularos`: aplikacja liczy klasę sama (`ask` może ją tylko podnieść), odrzuca
   *  `origin` inne niż `local` i stosuje paczkę w całości albo wcale. */
  "app.do": { id: string; changes: HostAppChange[]; ask: boolean; from: HostAppCaller; origin: "local" };
  "app.show": { screen: string; from: HostAppCaller };
  "app.log": Record<string, never>;
}

/** Para klucz–wartość paczki `app.do`. */
export interface HostAppChange { key: string; value: string }
/** Wołający polecenia: skrót sesji, rodzaj agenta, nazwa folderu (aplikacja pokazuje najwyżej 24 znaki). `sid` =
 *  pełna sesja wołającego, rozpoznana przez werdykt usługi (nigdy z ciała żądania); usługa dokłada ją wyłącznie do
 *  ramek z kluczami `session.*`, które działają tylko na tej sesji. */
export interface HostAppCaller { sid8: string; agent: "claude" | "codex" | "terminal"; folder: string; sid?: string }
/** Wynik `app.do`. `applied` dopiero po odczycie stanu przez aplikację. */
export type HostAppDoResult = "applied" | "declined" | "timeout" | "busy" | "no-notch" | "failed";
/** Zamknięta lista powodów `app.do` / `app.show`. */
export const HOST_APP_REASONS = [
  "switch-off", "bad-key", "bad-value", "agent-value", "one-exposes", "cooling-down", "queue-full", "not-local",
  "no-screen", "apply-failed", "no-session", "pin-limit",
] as const;
export type HostAppReason = typeof HOST_APP_REASONS[number];
/** Przyczyna wyniku `failed`: id z zamkniętej listy `AGENT_CAUSES` (daemon agent-ops/wire.ts, `AppOpsCause` w
 *  AppOpsWire.swift). Usługa przepuszcza wyłącznie id z tej listy. */
export type HostAppCause = string;
/** Wpis dziennika zmian aplikacji (`app.log`); `cause` tylko przy `failed`. */
export interface HostAppLogEntry { at: string; agent: "claude" | "codex" | "terminal"; key: string; value: string; result: HostAppDoResult; cause?: HostAppCause }
/** Wartości wyników (HostResultFrame.value) per polecenie. */
export interface HostCmdValue {
  lines: string[];
  type: { ok: true; token: string } | { ok: false; reason: HostRefusal };
  submit: { ok: boolean; reason?: HostRefusal };
  focus: "focused" | "gone";
  resume: HostOpenResult;
  attach: HostOpenResult;
  /** Wynik `osascript` w aplikacji (kształt OsaResult demona bez spawnError): code null = sygnał. */
  osa: { stdout: string; stderr: string; code: number | null; killed: boolean };
  /** 409 = limit sesji / bad-text, 500 = brak widoku. */
  spawn: HostOpenResult;
  keys: { ok: true } | { ok: false; reason: HostRefusal };
  "app.read": { values: Record<string, string> };
  "app.do": { result: HostAppDoResult; results: { key: string; result: HostAppDoResult; undo?: string }[]; reason?: HostAppReason; cause?: HostAppCause };
  "app.show": { result: "shown" | "declined" | "failed"; reason?: HostAppReason };
  "app.log": { entries: HostAppLogEntry[] };
}
export type HostCmdOp = keyof HostCmdArgs;
export type DaemonCmdFrame = { [K in HostCmdOp]: { t: "cmd"; reqId: string; op: K; args: HostCmdArgs[K] } }[HostCmdOp];
export type DaemonFrame = DaemonWelcomeFrame | DaemonErrorFrame | DaemonCmdFrame | DaemonPingFrame;
