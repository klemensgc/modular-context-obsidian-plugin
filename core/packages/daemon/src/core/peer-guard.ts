/** Peer guard (krok 11): kto jest po drugiej stronie połączenia HTTP z tablicą.
 *
 *  Trasy decyzyjne (/api/respond, /api/terminal/send, /api/commander/send, /api/retry, /api/nudge
 *  z „now", /api/master z włączeniem nudge, włączenie kanału Terminal.app w /api/settings) nie mogą
 *  być wołane przez agenta: claude albo codex, który przez `curl` zatwierdziłby sobie uprawnienie
 *  albo wpisał tekst (i Enter) do innego terminala. /api/resume i /api/focus (gdy otwiera nowe okno)
 *  odmawiają tylko rozpoznanemu agentowi. Strzeżone trasy rutyn (`ROUTINE_GUARDED_ROUTES`, WP1-E11)
 *  i /api/config są fail-closed także przy awarii lsof. Po accept, póki
 *  klient czeka na odpowiedź, połączenie jest ESTABLISHED: `lsof -iTCP:<port klienta>` daje pid
 *  klienta, a łańcuch przodków z ProcTable mówi, czy w nim jest agent.
 *
 *  To heurystyka, nie granica bezpieczeństwa: agent może otworzyć okno Terminala osascriptem albo
 *  wyjść spod łańcucha (launchctl, `env -i` + podwójny fork). Granica to dopiero sekret człowieka —
 *  temat rundy „nadzorcy". Punkty rozszerzenia na tę rundę: `identifyPeer` (czysta funkcja
 *  z wstrzykiwanymi zależnościami) i `PeerPolicy` (decyzja per trasa). Jedyny wyjątek dla agentów:
 *  trasy `/api/agent/*` polecenia `modularos` (agent-routes.ts, werdykt w agent-verdict.ts). Same niczego
 *  nie wykonują: każdy odczyt i każdą zmianę robi aplikacja, a bez niej odpowiadają `no-app`. Wszystkie
 *  trasy z tego pliku zostają bez wyjątku.
 *
 *  Nadzorca: pod aplikacją (`MC_DOCK_SUPERVISOR=stdin`) demon zna pid swojego nadzorcy
 *  (`process.ppid` = proces modularOS.app, sprawdzany przy każdej identyfikacji). Klient, którego pid
 *  z lsof jest DOKŁADNIE tym pidem, nie jest oceniany po odziedziczonym środowisku (`ps -E`): aplikację
 *  otwartą `open` z powłoki agenta macOS startuje z env tej powłoki (CLAUDECODE=1…), a `unsetenv` w
 *  aplikacji nie zmienia tego, co pokazuje `ps -E`. Łańcuch przodków sprawdzamy dalej (aplikacja jako
 *  dziecko agenta = agent), a urwany łańcuch dalej daje `no-chain`. Inne pidy — w tym dzieci aplikacji —
 *  bez zmian.
 *
 *  Zero *Sync: lsof i ps przez asynchroniczny execFile z limitem czasu. */
import { execFile } from "node:child_process";
import type { IncomingMessage } from "node:http";
import type { ProcInfo, ProcTable } from "../proc-table";

export type PeerKind = "human" | "agent" | "unknown";
export type PeerUnknownReason = "lsof-error" | "timeout" | "no-match" | "no-chain" | "closed";

export interface PeerInfo {
  pid: number | null;
  kind: PeerKind;
  /** Rodzaj agenta w łańcuchu (kind = agent). */
  agent?: "claude" | "codex";
  /** --session-id / -r najbliższego agenta w łańcuchu, gdy da się go odczytać z argv. */
  agentSid?: string | null;
  /** Klient to ten sam proces co serwer (testy w procesie). */
  self?: boolean;
  /** Klient to nadzorca demona (proces aplikacji, `MC_DOCK_SUPERVISOR=stdin`): env nie był oceniany. */
  supervisor?: boolean;
  /** pid klienta i jego przodkowie (diagnostyka). */
  chain?: number[];
  reason?: PeerUnknownReason;
  /** Zdalny klient furtki (WP-REMOTE §3 p. 3): syntetyczny `PeerInfo {pid:null, kind:"human", remote:{device}}`
   *  do audytu wywołań w procesie — nigdy wynik identyfikacji lsof. */
  remote?: { device: string };
}

/** Strzeżone trasy rutyn (spec D2 v2 §6.4, R16; WP1-E11): uruchamiają agenta (`run`), zapisują szablon,
 *  który zostanie uruchomiony (`approve`, `create`, `update`), albo zmieniają zbieranie danych (`delete`,
 *  `import`, `forget`, `exclude` z `excluded:false`). Bez guardu: `list`, `detect`, `dismiss`, `snooze`,
 *  `exclude` z `excluded:true` (odczyt i zawężanie). */
export const ROUTINE_GUARDED_ROUTES = [
  "/api/routines/approve", "/api/routines/create", "/api/routines/update", "/api/routines/delete",
  "/api/routines/run", "/api/routines/import", "/api/routines/forget", "/api/routines/exclude",
] as const;
export type RoutineGuardedRoute = typeof ROUTINE_GUARDED_ROUTES[number];
/** Trasy chronione. /api/settings tylko z `terminalAppSend: true` w ciele, /api/nudge tylko z
 *  `action: "now"`, /api/master tylko z `nudges: true`, /api/focus tylko gdy fokus otwiera nowe okno
 *  Terminala (`claude attach`), /api/resume zawsze (nowe okno z `claude -r`), /api/config zawsze
 *  (GET i POST: imię właściciela trafia do promptów, zgody głosu i rutyn — K0-14, spec D5 §8.4),
 *  trasy rutyn z `ROUTINE_GUARDED_ROUTES` (/api/routines/exclude tylko bez `excluded: true`). */
export type GuardedRoute = "/api/terminal/send" | "/api/commander/send" | "/api/respond" | "/api/settings"
  | "/api/retry" | "/api/nudge" | "/api/master" | "/api/focus" | "/api/resume" | "/api/config" | RoutineGuardedRoute
  | FocusGuardedRoute | "/api/commander/plan" | ProjectGuardedRoute | WidgetGuardedRoute | R3C1GuardedRoute | TidyGuardedRoute | ArchiveGuardedRoute | GlaukaGuardedRoute
  | FollowGuardedRoute | "/api/remote/sync" | "/api/agents/mute";
/** Runda 2 widgetu (14.11): przypięcie/dzwonek, odpowiedź na pytanie i zgoda — jak /api/respond i /api/watch
 *  (agent-caller = 403; nieustalony klient = 403 poza awarią lsof). Tekst bez pytania z /api/answer przechodzi
 *  dodatkowo politykę /api/terminal/send (fail-closed). /api/focus-tab bez guardu (jak /api/focus z `open: false`). */
export const WIDGET_GUARDED_ROUTES = ["/api/pin", "/api/answer", "/api/permission"] as const;
export type WidgetGuardedRoute = typeof WIDGET_GUARDED_ROUTES[number];
/** R3 C1 (kontrakt R3 §4.1): skupienie tabów i obejrzenie końca workflowu — jak /api/pin (agent-caller = 403;
 *  nieustalony klient = 403 poza awarią lsof). /api/away/ack bez guardu (zmienia tylko stan widoku). */
export const R3_C1_GUARDED_ROUTES = ["/api/focus-mode", "/api/workflow-ends/seen"] as const;
export type R3C1GuardedRoute = typeof R3_C1_GUARDED_ROUTES[number];
/** Sprzątanie listy (16.11, `tidy-routes.ts`): schowanie wiersza i „Clear finished” — jak /api/pin (agent-caller = 403;
 *  nieustalony klient = 403 poza awarią lsof). */
export const TIDY_GUARDED_ROUTES = ["/api/dismiss", "/api/tidy"] as const;
export type TidyGuardedRoute = typeof TIDY_GUARDED_ROUTES[number];
/** Archiwum wierszy (Hide i Undo, Settings > Archived > Show): jak /api/dismiss — agent nie ukrywa ani nie przywraca
 *  cudzych wierszy (agent-caller = 403; nieustalony klient = 403 poza awarią lsof). */
export const ARCHIVE_GUARDED_ROUTES = ["/api/archive", "/api/unarchive"] as const;
export type ArchiveGuardedRoute = typeof ARCHIVE_GUARDED_ROUTES[number];
/** WP-FOLLOW-CUSTOMIZE (§6.2, `follow-routes.ts`): śledzenie agenta albo grupy i „Unfollow All” — jak /api/pin (agent-caller
 *  = 403; nieustalony klient = 403 poza awarią lsof). /api/focus-group bez guardu (jak /api/focus-tab). */
export const FOLLOW_GUARDED_ROUTES = ["/api/follow", "/api/follow/clear"] as const;
export type FollowGuardedRoute = typeof FOLLOW_GUARDED_ROUTES[number];
/** WP-GLAUKA-ROZMOWA §5.5: dopisek akcji rozmowy do dziennika — agent nie dopisze sobie wpisu (agent-caller = 403;
 *  nieustalony klient = 403 poza awarią lsof, jak /api/pin). */
export const GLAUKA_GUARDED_ROUTES = ["/api/glauka/did", "/api/glauka/prompt", "/api/glauka/draft", "/api/glauka/draft/target", "/api/glauka/draft/undo", "/api/glauka/draft/send", "/api/glauka/draft/close", "/api/glauka/draft/get", "/api/glauka/sent",
  // Agent Gallery 1B: doradcy, kontekst ze ścieżek, opinia — tylko pewny człowiek.
  "/api/glauka/advisors", "/api/glauka/advisors/context", "/api/glauka/advisor/ask",
  // Agent Gallery 2B: zbiór promptów, okno Recent, vault — tylko pewny człowiek.
  "/api/glauka/prompts", "/api/glauka/recent", "/api/glauka/vault",
  // Archiwum pracy: streszczenia cudzych sesji i ich usuwanie — agent ani nie czyta, ani nie kasuje.
  "/api/glauka/work",
  // Onboarding 2 (plan §1): krok Learn okna Set Up — jak zbiór promptów, tylko pewny człowiek.
  "/api/onboarding",
  // Karta agenta: streszczenie cudzej rozmowy — agent nie czyta kart innych agentów; tylko pewny człowiek.
  "/api/glauka/card",
  // Model i wysiłek Glauki: agent nie podniesie sobie kosztu wywołań na koncie człowieka.
  "/api/glauka/models",
  // Zgoda na odczyt pliku spoza projektów i notatek: stuknięcie człowieka, nigdy agenta.
  "/api/glauka/read"] as const;
export type GlaukaGuardedRoute = typeof GLAUKA_GUARDED_ROUTES[number];
/** Runda focus (WP-FOCUS, K0-54, K0-55): zamykanie, cofnięcie, obserwacja i potwierdzenie alarmu — jak trasy
 *  decyzji (agent-caller = 403). /api/close (sygnał do procesu agenta) fail-closed także przy awarii lsof;
 *  /api/commander/plan strzeżony leniwie — tylko gdy plan niesie akcje (close/watch), wtedy też fail-closed. */
export const FOCUS_GUARDED_ROUTES = ["/api/close", "/api/close/undo", "/api/watch", "/api/alarm/ack"] as const;
export type FocusGuardedRoute = typeof FOCUS_GUARDED_ROUTES[number];
/** Runda nocna (WP-NOC K.4, K.5; K0-61, K0-62, K0-65): przypięcie, nazwy, grupy, przypisania, uruchomienie agenta
 *  i przerwanie tury. Spawn = `cwd` + polecenie, czyli wykonanie kodu: agent nie uruchamia sobie agentów.
 *  Wszystkie fail-closed (agent = 403 `agent-caller`, każdy nieustalony klient = 403 `peer-unknown`, także przy
 *  awarii lsof), identyfikacja od accept. GET /api/projects bez guardu. */
export const PROJECT_GUARDED_ROUTES = [
  "/api/projects/add", "/api/projects/remove", "/api/projects/rename", "/api/projects/group", "/api/projects/assign",
  // WP-FOLLOW-CUSTOMIZE §4: zmiana nazwy i folderów grupy własnej.
  "/api/projects/group/update",
  "/api/spawn", "/api/interrupt",
] as const;
export type ProjectGuardedRoute = typeof PROJECT_GUARDED_ROUTES[number];
const FAIL_CLOSED_PROJECTS: ReadonlySet<string> = new Set<string>(PROJECT_GUARDED_ROUTES);
/** Trasy, na których identyfikacja startuje od razu po accept (równolegle z czytaniem ciała).
 *  Pozostałe trasy z GuardedRoute pytają leniwie — tylko gdy ciało/ścieżka wymaga werdyktu
 *  (/api/routines/exclude: dopiero gdy ciało nie ma `excluded: true`, spec D2 §6.4). */
export const GUARDED_ROUTES: ReadonlySet<string> = new Set<GuardedRoute>(["/api/terminal/send", "/api/commander/send", "/api/respond", "/api/settings", "/api/retry", "/api/config",
  ...ROUTINE_GUARDED_ROUTES.filter((r) => r !== "/api/routines/exclude"), ...FOCUS_GUARDED_ROUTES, ...PROJECT_GUARDED_ROUTES,
  ...WIDGET_GUARDED_ROUTES, ...R3_C1_GUARDED_ROUTES, ...TIDY_GUARDED_ROUTES, ...ARCHIVE_GUARDED_ROUTES, ...FOLLOW_GUARDED_ROUTES, ...GLAUKA_GUARDED_ROUTES, "/api/remote/sync", "/api/agents/mute"]);
const FAIL_CLOSED_ROUTINES: ReadonlySet<string> = new Set<string>(ROUTINE_GUARDED_ROUTES);
export type PeerVerdict = "allow" | "agent-caller" | "peer-unknown";
export type PeerPolicy = (route: GuardedRoute, peer: PeerInfo, body: unknown) => PeerVerdict;

export interface LsofResult {
  code: number | null;
  stdout: string;
  /** spawn = nie uruchomiono (ENOENT…), signal = zabity, timeout = przekroczony limit. */
  failed?: "spawn" | "signal" | "timeout";
}

/** To, czego identyfikacja potrzebuje od ProcTable. `refresh({fresh:true})` = migawka z `ps`
 *  uruchomionego PO wywołaniu (nie dołączenie do odświeżenia, które wystartowało wcześniej). */
export type PeerProcTable = Pick<ProcTable, "get" | "ancestors" | "ok"> & { refresh(opts?: { fresh?: boolean }): Promise<void> };

export interface IdentifyDeps {
  lsof(args: string[], timeoutMs: number): Promise<LsofResult>;
  procTable: PeerProcTable;
  /** Środowisko procesu (`ps -E`): łapie osierocony proces agenta (podwójny fork dziedziczy env). */
  envOf?(pid: number): Promise<string | null>;
  selfPid: number;
  /** pid nadzorcy demona (aplikacja); null/brak = demon bez nadzorcy (launchd, wtyczka, testy). Ten jeden pid
   *  nie jest oceniany po `ps -E` — łańcuch przodków tak (patrz nagłówek). */
  supervisorPid?: number | null;
  /** Limit etapu lsof (ms), domyślnie 1500. Przekroczenie = `timeout` (awaria narzędzia). */
  timeoutMs?: number;
  /** Limit klasyfikacji pidu (ProcTable + ps -E), domyślnie 2500. Przekroczenie = `no-chain`. */
  classifyTimeoutMs?: number;
}

export const PEER_LSOF_TIMEOUT_MS = 1000;
/** Limit etapu lsof (z zapasem na start procesu). */
export const PEER_TOTAL_TIMEOUT_MS = 1500;
/** Limit klasyfikacji: do dwóch `ps -axo` (dołączenie do trwającego + świeże) i `ps -E`. */
export const PEER_CLASSIFY_TIMEOUT_MS = 2500;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Wyjście `lsof -F pn` → pidy, które trzymają STRONĘ KLIENTA połączenia
 *  (`127.0.0.1:<remotePort>->127.0.0.1:<localPort>`); strona serwera ma odwrócone końce. */
export function parseLsofClients(stdout: string, remotePort: number, localPort: number): number[] {
  const want = `127.0.0.1:${remotePort}->127.0.0.1:${localPort}`;
  const out: number[] = [];
  let pid: number | null = null;
  for (const line of stdout.split("\n")) {
    if (line.startsWith("p")) {
      const n = Number(line.slice(1));
      pid = Number.isInteger(n) && n > 0 ? n : null;
    } else if (line.startsWith("n") && pid !== null && line.slice(1).trim() === want && !out.includes(pid)) out.push(pid);
  }
  return out;
}

/** Agent w jednym procesie łańcucha. Celowo szerzej niż agentOf z proc-table: `claude -p`,
 *  podkomendy i node z paczką claude-code też są agentem. */
export function agentInProc(p: ProcInfo): "claude" | "codex" | null {
  if (p.comm === "claude" || p.exe.includes("/claude/versions/") || p.args.includes("@anthropic-ai/claude-code")) return "claude";
  if (p.comm === "codex" || p.args.includes("@openai/codex")) return "codex";
  return null;
}

function sidFromArgs(args: string): string | null {
  const tokens = args.split(/\s+/);
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    for (const flag of ["--session-id", "--resume", "-r"]) {
      const v = t === flag ? tokens[i + 1] : t.startsWith(`${flag}=`) ? t.slice(flag.length + 1) : null;
      if (v && UUID.test(v)) return v.toLowerCase();
    }
  }
  return null;
}

/** Znaczniki środowiska sesji Claude Code (ustawiane w powłokach narzędzia Bash i ich dzieciach) i zadania Codexa
 *  uruchomionego na prośbę drugiej osoby (`MC_MP_CODEX_TASK=1`). Ten drugi ma sam proces `codex`; polecenia modelu
 *  dostają środowisko przez `shell_environment_policy.inherit="core"`, które go pomija, więc osierocone polecenie
 *  modelu nie jest nim rozpoznawane (agentem jest tylko przez łańcuch procesów, póki żyją rodzice).
 *  Etap 2: agent odpowiadający innym (`MC_MP_AGENT_TASK=1`, Superagent) nie ma narzędzi uruchamiających polecenia;
 *  znacznik jest po to, żeby jego proces nigdy nie uchodził za człowieka. */
export function envHasAgent(env: string): boolean {
  return /(?:^|\s)CLAUDECODE=1(?:\s|$)/.test(env) || /(?:^|\s)CLAUDE_CODE_ENTRYPOINT=/.test(env) || /(?:^|\s)MC_MP_(?:CODEX|AGENT)_TASK=1(?:\s|$)/.test(env);
}

/** Wyścig obietnicy z limitem czasu; po limicie wynik `onTimeout()`. */
async function withTimeout<T>(p: Promise<T>, ms: number, onTimeout: () => T): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | null = null;
  const timeout = new Promise<T>((resolve) => {
    timer = setTimeout(() => resolve(onTimeout()), ms);
    timer.unref?.();
  });
  try { return await Promise.race([p, timeout]); }
  finally { if (timer) clearTimeout(timer); }
}

/** Kto trzyma stronę klienta połączenia. Nigdy nie odrzuca; klasa `unknown` niesie powód.
 *
 *  Dwa etapy z osobnymi limitami (review kroku 11): `timeout`/`lsof-error` znaczą WYŁĄCZNIE awarię
 *  lsof — tylko na nie polityka bywa fail-open. Gdy pid klienta jest już znany, przekroczenie czasu
 *  albo błąd ps/ps -E w klasyfikacji daje `no-chain` (fail-closed): agent, który spowolni `ps`
 *  (tysiące procesów, długie argv), nie może w ten sposób zamienić się w „awarię narzędzia". */
export async function identifyPeer(sock: { remotePort?: number; localPort?: number }, deps: IdentifyDeps): Promise<PeerInfo> {
  const remote = sock.remotePort, local = sock.localPort;
  if (!remote || !local) return { pid: null, kind: "unknown", reason: "closed" };
  const r = await withTimeout(runLsof(remote, deps), deps.timeoutMs ?? PEER_TOTAL_TIMEOUT_MS,
    (): LsofResult => ({ code: null, stdout: "", failed: "timeout" }));
  return classifyLsof(r, remote, local, deps);
}

async function runLsof(remote: number, deps: IdentifyDeps): Promise<LsofResult> {
  try { return await deps.lsof(["-nP", "-w", `-iTCP:${remote}`, "-F", "pn"], PEER_LSOF_TIMEOUT_MS); }
  catch { return { code: null, stdout: "", failed: "spawn" }; }
}

async function classifyLsof(r: LsofResult, remote: number, local: number, deps: IdentifyDeps): Promise<PeerInfo> {
  if (r.failed === "timeout") return { pid: null, kind: "unknown", reason: "timeout" };
  if (r.failed) return { pid: null, kind: "unknown", reason: "lsof-error" };
  const pids = parseLsofClients(r.stdout, remote, local);
  const others = pids.filter((p) => p !== deps.selfPid);
  if (!others.length) {
    if (pids.includes(deps.selfPid)) return { pid: deps.selfPid, kind: "human", self: true, chain: [deps.selfPid] };
    // kod 1 i puste wyjście = nikt nie trzyma połączenia (klient zniknął albo się ukrywa).
    return { pid: null, kind: "unknown", reason: r.code === 0 || r.code === 1 ? "no-match" : "lsof-error" };
  }
  // Ten sam deskryptor może trzymać kilka procesów (fork) — agentem jest całość, gdy którykolwiek nim jest.
  let first: PeerInfo | null = null;
  for (const pid of others) {
    const info = await withTimeout(classifyPid(pid, deps).catch((): PeerInfo => ({ pid, kind: "unknown", reason: "no-chain" })),
      deps.classifyTimeoutMs ?? PEER_CLASSIFY_TIMEOUT_MS, (): PeerInfo => ({ pid, kind: "unknown", reason: "no-chain" }));
    if (info.kind === "agent") return info;
    if (info.kind === "unknown") return info;
    first ??= info;
  }
  return first!;
}

async function classifyPid(pid: number, deps: IdentifyDeps): Promise<PeerInfo> {
  const table = deps.procTable;
  // fresh: odświeżenie okresowe w locie mogło wystartować, ZANIM klient powstał — jego migawka nie
  // zna pidu; wtedy czekamy na nie i robimy jeszcze jedno `ps` (inaczej fałszywe 403 dla człowieka).
  if (!table.get(pid)) await table.refresh({ fresh: true });
  if (!table.get(pid)) return { pid, kind: "unknown", reason: "no-chain" };
  const procs = [table.get(pid)!, ...table.ancestors(pid)];
  const chain = procs.map((p) => p.pid);
  for (const p of procs) {
    const agent = agentInProc(p);
    if (agent) return { pid, kind: "agent", agent, agentSid: sidFromArgs(p.args), chain };
  }
  // Łańcuch musi dojść do launchd (pid 1); urwany = nie wiemy, kto jest wyżej.
  if (chain[chain.length - 1] !== 1) return { pid, kind: "unknown", reason: "no-chain", chain };
  // Proces aplikacji-nadzorcy: jego env bywa odziedziczony po powłoce, z której ktoś zrobił `open` (agent albo
  // człowiek) — o agentowości mówi tu tylko łańcuch, sprawdzony wyżej.
  if (deps.supervisorPid && deps.supervisorPid > 1 && pid === deps.supervisorPid) return { pid, kind: "human", supervisor: true, chain };
  if (deps.envOf) {
    // null/wyjątek = `ps -E` zawiódł (limit, błąd) — bez środowiska nie wykluczymy osieroconego
    // agenta, więc fail-closed (no-chain), nie „human".
    const env = await deps.envOf(pid).catch(() => null);
    if (env === null) return { pid, kind: "unknown", reason: "no-chain", chain };
    if (envHasAgent(env)) return { pid, kind: "agent", agent: /(?:^|\s)MC_MP_CODEX_TASK=1(?:\s|$)/.test(env) ? "codex" : "claude", agentSid: null, chain };
  }
  return { pid, kind: "human", chain };
}

/** Domyślna polityka (kontrakt kroku 11 + review). Fail-open tylko wtedy, gdy zawiedzie samo lsof
 *  (lsof-error, timeout — pid klienta nieznany) — kliknięcia z tablicy działają dalej; no-match /
 *  no-chain przy otwartym połączeniu znaczy klienta, który zniknął, się ukrywa albo spowolnił
 *  klasyfikację — na to agent ma wpływ.
 *  - terminal/send, settings, config: fail-closed zawsze (config: także GET — agent nie czyta ani nie
 *    zmienia imienia, języka, zgód głosu i rutyn; H-6: aplikacja i jej WKWebView to `human`);
 *  - trasy rutyn (`ROUTINE_GUARDED_ROUTES`, spec D2 §6.4): fail-closed zawsze — `run` uruchamia agenta
 *    z narzędziami, a `approve`/`create`/`update` zapisują tekst, który zostanie uruchomiony;
 *  - respond, commander/send, retry, nudge(now), master(nudges): jak wyżej (Enter w cudzej sesji);
 *  - focus (nowe okno attach), resume: odmowa wyłącznie dla agenta — okno z `claude attach/-r`
 *    niczego nie wpisuje do istniejącej sesji, a fałszywe 403 zepsułoby zwykłe kliknięcie;
 *  - runda focus: /api/close i /api/commander/plan z akcjami fail-closed zawsze (sygnał do procesu agenta);
 *    /api/close/undo, /api/watch, /api/alarm/ack jak respond (fail-open tylko przy lsof-error/timeout). */
export const defaultPeerPolicy: PeerPolicy = (route, peer) => {
  if (peer.kind === "agent") return "agent-caller";
  // WP-REMOTE §5.3: dziennik zmian zdalnego dostępu — TYLKO nadzorca (proces aplikacji). Zwykły człowiek,
  // proces tej samej usługi, nieustalony klient i awaria lsof = peer-unknown. Żadnego wyjątku dla agentów.
  if (route === "/api/remote/sync") return peer.kind === "human" && peer.supervisor === true ? "allow" : "peer-unknown";
  // „Hide” przy wcięciu: wyciszenie sesji wyłącznie z procesu aplikacji (nadzorcy); agent nie wycisza cudzych sesji.
  if (route === "/api/agents/mute") return peer.kind === "human" && peer.supervisor === true ? "allow" : "peer-unknown";
  if (peer.kind === "human") return "allow";
  if (route === "/api/focus" || route === "/api/resume") return "allow";
  if (route === "/api/terminal/send" || route === "/api/settings" || route === "/api/config" || FAIL_CLOSED_ROUTINES.has(route)) return "peer-unknown";
  if (route === "/api/close" || route === "/api/commander/plan") return "peer-unknown";
  if (FAIL_CLOSED_PROJECTS.has(route)) return "peer-unknown";
  return peer.reason === "lsof-error" || peer.reason === "timeout" ? "allow" : "peer-unknown";
};

/** Multiplayer (experimental): every `/api/multiplayer/*` route is fail-closed — only a `human` caller passes
 *  (an agent = `agent-caller`, an unidentified caller or an lsof failure = `peer-unknown`). A route registered as
 *  `human-or-agent` also lets an identified agent through (it may only record a proposal that a human sends). */
export const MULTIPLAYER_ROUTE_PREFIX = "/api/multiplayer/";
export function multiplayerPeerVerdict(guard: "human" | "human-or-agent", peer: PeerInfo): PeerVerdict {
  if (peer.remote) return "peer-unknown";
  if (peer.kind === "human") return "allow";
  if (peer.kind === "agent") return guard === "human-or-agent" ? "allow" : "agent-caller";
  return "peer-unknown";
}

export function defaultLsof(args: string[], timeoutMs: number): Promise<LsofResult> {
  return new Promise((resolve) => {
    execFile("/usr/sbin/lsof", args, { timeout: timeoutMs, killSignal: "SIGKILL", encoding: "utf8", maxBuffer: 1024 * 1024 },
      (err, stdout) => {
        if (!err) return resolve({ code: 0, stdout: String(stdout) });
        const e = err as NodeJS.ErrnoException & { killed?: boolean; signal?: string | null; code?: number | string };
        if (e.killed) return resolve({ code: null, stdout: "", failed: "timeout" });
        if (typeof e.code === "string") return resolve({ code: null, stdout: "", failed: "spawn" });
        if (e.signal) return resolve({ code: null, stdout: "", failed: "signal" });
        resolve({ code: typeof e.code === "number" ? e.code : null, stdout: String(stdout ?? "") });
      });
  });
}

/** `ps -E -ww -o command= -p <pid>`: polecenie z doklejonym środowiskiem (macOS). */
export function defaultEnvOf(pid: number): Promise<string | null> {
  return new Promise((resolve) => {
    execFile("/bin/ps", ["-E", "-ww", "-o", "command=", "-p", String(pid)], { timeout: 500, killSignal: "SIGKILL", encoding: "utf8", maxBuffer: 1024 * 1024 },
      (err, stdout) => resolve(err ? null : String(stdout)));
  });
}

export interface PeerGuardOptions {
  /** Tabela procesów (ta sama co demona); getter, bo DockCore ustawia ją przy starcie. */
  procTable?: () => PeerProcTable | undefined;
  policy?: PeerPolicy;
  lsof?: IdentifyDeps["lsof"];
  envOf?: IdentifyDeps["envOf"] | null;
  selfPid?: number;
  /** pid nadzorcy demona czytany przy każdej identyfikacji (demon: `process.ppid` pod `MC_DOCK_SUPERVISOR=stdin`,
   *  po zniknięciu aplikacji ppid = 1 → null). Brak = żadnego wyjątku. */
  supervisorPid?: () => number | null;
  timeoutMs?: number;
  classifyTimeoutMs?: number;
  /** Pełne nadpisanie identyfikacji (testy, osadzenia bez lsof). */
  identify?: (req: IncomingMessage) => Promise<PeerInfo>;
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export type PeerCheck =
  | { allow: true; peer: PeerInfo }
  | { allow: false; status: 403; error: "agent-caller" | "peer-unknown"; peer: PeerInfo };

const EMPTY_TABLE: PeerProcTable = {
  get: () => undefined, ancestors: () => [], refresh: () => Promise.resolve(), ok: false,
};

export class PeerGuard {
  private readonly cache = new WeakMap<object, Promise<PeerInfo>>();
  private readonly policy: PeerPolicy;
  private readonly log: NonNullable<PeerGuardOptions["log"]>;

  constructor(private readonly opts: PeerGuardOptions = {}) {
    this.policy = opts.policy ?? defaultPeerPolicy;
    this.log = opts.log ?? (() => undefined);
  }

  /** Atrapa dla testów i osadzeń, które nie mają kogo pytać: stały wynik identyfikacji. */
  static fixed(peer: PeerKind | PeerInfo, policy?: PeerPolicy): PeerGuard {
    const info: PeerInfo = typeof peer === "string" ? { pid: peer === "unknown" ? null : 4242, kind: peer, ...(peer === "unknown" ? { reason: "no-match" as const } : {}) } : peer;
    return new PeerGuard({ identify: async () => ({ ...info }), ...(policy ? { policy } : {}) });
  }

  /** Identyfikacja klienta żądania; wynik pewny (human/agent) zapamiętany per gniazdo (keep-alive płaci raz). */
  identify(req: IncomingMessage): Promise<PeerInfo> {
    if (this.opts.identify) return this.opts.identify(req);
    const sock = req.socket;
    const hit = this.cache.get(sock);
    if (hit) return hit;
    const p = identifyPeer({ remotePort: sock.remotePort, localPort: sock.localPort }, {
      lsof: this.opts.lsof ?? defaultLsof,
      procTable: this.opts.procTable?.() ?? EMPTY_TABLE,
      ...(this.opts.envOf === null ? {} : { envOf: this.opts.envOf ?? defaultEnvOf }),
      selfPid: this.opts.selfPid ?? process.pid,
      supervisorPid: this.opts.supervisorPid?.() ?? null,
      ...(this.opts.timeoutMs !== undefined ? { timeoutMs: this.opts.timeoutMs } : {}),
      ...(this.opts.classifyTimeoutMs !== undefined ? { classifyTimeoutMs: this.opts.classifyTimeoutMs } : {}),
    });
    this.cache.set(sock, p);
    void p.then((info) => { if (info.kind === "unknown" && this.cache.get(sock) === p) this.cache.delete(sock); });
    return p;
  }

  /** Werdykt polityki dla trasy; `peer` (już zidentyfikowany) pozwala zacząć lsof równolegle z czytaniem ciała. */
  async check(route: GuardedRoute, req: IncomingMessage, body: unknown, peer?: Promise<PeerInfo>): Promise<PeerCheck> {
    const info = await (peer ?? this.identify(req));
    const verdict = this.policy(route, info, body);
    if (verdict === "allow") {
      if (info.kind === "unknown") this.log("peer.unverified", { route, reason: info.reason ?? null });
      return { allow: true, peer: info };
    }
    this.log("peer.refused", { route, kind: info.kind, reason: info.reason ?? null });
    return { allow: false, status: 403, error: verdict, peer: info };
  }
}
