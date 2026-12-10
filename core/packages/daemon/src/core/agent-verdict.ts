/** Werdykt tras `/api/agent/*` (kontrakt N17 §5): kto woła polecenie `modularos` i czy wolno mu czytać albo zmieniać
 *  aplikację. Werdykt to lista nazwanych reguł (`AGENT_RULES`) w stałej kolejności, wspólna dla wszystkich tras, także
 *  odczytów; pierwsza reguła, która odmawia, wygrywa. Każdą da się wyłączyć w teście mutacyjnym
 *  (agent-mutations.test.ts): zestaw scenariuszy musi wtedy zmienić wynik.
 *
 *  Reguły działają na faktach o wołającym (`CallerFacts`), które zbiera `gatherCallerFacts` (lsof i łańcuch procesów
 *  z peer guard, argv klienta, drzewo procesów usługi, znacznik obcej tury, przełącznik z ramki nadzorcy). Zbieranie
 *  jest fail-closed: każdy brak wiedzy daje fakt, który odmawia.
 *
 *  To nadal heurystyka (peer-guard.ts, nagłówek). Twardą granicą jest aplikacja jako jedyny wykonawca: usługa sama
 *  niczego nie zmienia i przekazuje paczkę do aplikacji, która liczy klasę zmiany jeszcze raz u siebie. */
import { realpath as fsRealpath } from "node:fs/promises";
import { dirname } from "node:path";
import { agentInProc, type PeerInfo, type PeerProcTable } from "./peer-guard";
import { shellSplit } from "../hooks/shell";
import type { ProcInfo } from "../proc-table";
import { descendantsOf, processTable, runPs, type ProcRow, type PsRun } from "../multiplayer/proc-tree";

export type AgentRoute = "state" | "change" | "show" | "log";
export type VerdictRefusal = "remote" | "unknown-caller" | "use-command" | "service-spawned" | "foreign-turn" | "switch-off";

/** Fakty o wołającym jednej trasy. */
export interface CallerFacts {
  route: AgentRoute;
  peer: PeerInfo;
  /** Klient to `Contents/Helpers/node` tego pakietu z `Contents/Resources/daemon/modularos.cjs` tego pakietu. */
  ownCommand: boolean;
  /** Klient pochodzi od usługi (jej pid w łańcuchu albo proces z zapisanego drzewa jej zadań); null = nie wiadomo. */
  serviceSpawned: boolean | null;
  /** Sesja najbliższego `claude` albo `codex` w łańcuchu; null = wołający bez agenta albo sesja nieznana. */
  sid: string | null;
  /** Sesje KAŻDEGO agenta w łańcuchu przodków (hooki, feed `claude agents`, terminal, argv); `sid` to pierwsza sesja
   *  najbliższego. Zagnieżdżony `claude -p` albo `codex exec` nie zasłania sesji agenta, który go uruchomił. */
  sids: string[];
  /** Najbliższy agent w łańcuchu. */
  agent: "claude" | "codex" | null;
  /** Agent w łańcuchu, którego sesji nie wskazuje żadne źródło (obcej tury nie da się sprawdzić). */
  agentUnknown: boolean;
  /** Klient ma terminal sterujący (kolumna `tty` z `ps`). */
  tty: boolean;
  /** W łańcuchu przodków jest znana aplikacja terminala, multiplekser albo `sshd`. */
  terminalApp: boolean;
  /** W łańcuchu przodków jest powłoka logowania (`-zsh`, `-bash`: argv[0] z myślnikiem, bez dalszych argumentów)
   *  albo `login`, przez które terminal uruchamia powłokę człowieka. */
  loginShell?: boolean;
  /** Bieżąca tura sesji przyszła spoza tego Maca albo od drugiej osoby. */
  foreignTurn: boolean;
  /** Przełącznik „Let agents change modularOS” (ramka `agent.state`); przed pierwszą ramką false. */
  switchOn: boolean;
}

export interface AgentRule {
  id: "R1" | "R2" | "R3" | "R4" | "R5" | "R6";
  name: string;
  refusal: VerdictRefusal;
  /** true = ta reguła odmawia. */
  refuses(f: CallerFacts): boolean;
}

/** Reguły w kolejności kontraktu. */
export const AGENT_RULES: readonly AgentRule[] = Object.freeze([
  { id: "R1", name: "remote-client", refusal: "remote", refuses: (f: CallerFacts) => !!f.peer.remote },
  // Nieustalony wołający: lsof albo łańcuch nie powiedziały, kto woła, ALBO w łańcuchu jest agent (także rozpoznany
  // tylko po środowisku, np. osierocone polecenie w tle), ale żadne źródło nie wskazuje jego sesji, ALBO wołający bez
  // agenta w łańcuchu nie ma nad sobą ani znanej aplikacji terminala (także multipleksera i `sshd`), ani powłoki
  // logowania (proces osierocony po zdjęciu znaczników środowiska). Sam terminal sterujący nie wystarcza: `script -q
  // /dev/null modularos …` daje tty każdemu procesowi. Człowiek w Terminalu, iTerm, Ghostty, terminalu edytora, tmux
  // i przez ssh ma nad sobą aplikację albo powłokę logowania. Proces usługi (albo nieustalone drzewo) zostawia tę
  // odmowę R4, która i tak odmawia.
  { id: "R2", name: "unknown-caller", refusal: "unknown-caller",
    refuses: (f: CallerFacts) => f.peer.kind === "unknown"
      || (f.serviceSpawned === false && (f.agent !== null ? f.sid === null || f.agentUnknown : !f.terminalApp && !f.loginShell)) },
  { id: "R3", name: "own-command", refusal: "use-command", refuses: (f: CallerFacts) => !f.ownCommand },
  { id: "R4", name: "service-spawned", refusal: "service-spawned", refuses: (f: CallerFacts) => f.serviceSpawned !== false },
  { id: "R5", name: "foreign-turn", refusal: "foreign-turn", refuses: (f: CallerFacts) => f.foreignTurn },
  { id: "R6", name: "switch-off", refusal: "switch-off",
    refuses: (f: CallerFacts) => (f.route === "change" || f.route === "show") && !f.switchOn },
] as const);

/** Pierwsza odmowa albo null (wolno). `disabled` = identyfikatory reguł pominiętych (wyłącznie testy). */
export function agentVerdict(f: CallerFacts, disabled: ReadonlySet<string> = new Set()): VerdictRefusal | null {
  for (const r of AGENT_RULES) if (!disabled.has(r.id) && r.refuses(f)) return r.refusal;
  return null;
}

// ── Obca tura ──────────────────────────────────────────────────────────────────────────────────────────

/** Okno, w którym UserPromptSubmit sesji należy do wpisu z zewnątrz (ms od chwili wpisu). */
export const FOREIGN_SUBMIT_WINDOW_MS = 10_000;
/** Wywołanie narzędzia starsze niż tyle przy UserPromptSubmit nie blokuje poręczenia: przerwane narzędzie (Esc w trakcie
 *  Bash) nie daje ani PostToolUse, ani Stop, a człowiek nie może zostać ze znacznikiem na zawsze. Wiek wpisu po prośbie
 *  o zgodę liczy się od jej rozstrzygnięcia (czekanie na kliknięcie go nie zużywa). Sam znacznik obcej tury nie wygasa
 *  z czasem.
 *
 *  Znane ograniczenie: zgoda klikana w terminalu agenta (`permission.shown` Claude'a bez karty, `codex.permission`)
 *  nie daje zdarzenia rozstrzygnięcia, więc nie odświeża wieku wpisu: polecenie zatwierdzone tam po dłuższym czekaniu
 *  liczy wiek od prośby. */
export const TOOL_STALE_MS = 30_000;
const SKEW_MS = 50;
const MAX_SESSIONS = 512;

function bounded<K, V>(m: Map<K, V>): void {
  while (m.size > MAX_SESSIONS) m.delete(m.keys().next().value!);
}

/** Tury sesji widziane przez usługę: znacznik obcej tury, liczba zakończonych tur i to, czy sesja wołała trasę agenta.
 *
 *  Znacznik obcej tury stawia udany wpis z telefonu, od drugiej osoby albo z innego Maca (InputService, wołający
 *  `remote`, `peer`, `peer-answer`, `own`) i Allow rozstrzygnięte z telefonu. Zdejmuje go dopiero UserPromptSubmit tej
 *  sesji, który nie wynika z takiego wpisu (lokalny prompt człowieka) i który usługa poręczyła (`vouchEvent`):
 *  przyszedł od procesu hooka tej sesji, poza trwającym wywołaniem narzędzia (`promptFromSessionHook`). Poręczenie
 *  dotyczy jednego obiektu zdarzenia (tego, który hook-intake wysyła do magazynu sesji), nie chwili: inne zdarzenie
 *  promptu tej sesji z tej samej milisekundy go nie przejmie. Samo zdarzenie promptu bez poręczenia znacznika nie
 *  zdejmuje: `POST /hook/observe` przyjmuje każdego lokalnego klienta. `Stop` go nie zdejmuje: polecenie uruchomione
 *  w tle w obcej turze odpala się także po jej końcu. */
export class AgentTurns {
  /** sid → chwile wpisów z zewnątrz, których UserPromptSubmit jeszcze nie przyszedł. */
  private readonly foreign = new Map<string, number[]>();
  private readonly lastPrompt = new Map<string, number>();
  private readonly done = new Map<string, number>();
  private readonly used = new Set<string>();
  /** Zdarzenia `prompt` poręczone przez usługę (hook tej sesji, poza narzędziem): sam obiekt zdarzenia. */
  private readonly vouchedEvents = new WeakSet<object>();
  /** sid → chwile poręczeń dla bezpośrednich wywołań `onPrompt(sid, at)` bez zdarzenia (`vouch`). Zdarzenia
   *  z magazynu sesji (`onEvent`) tej listy nie czytają. */
  private readonly vouched = new Map<string, number[]>();
  /** sid → wywołania narzędzi rozpoczęte (PreToolUse albo prośba o zgodę) bez PostToolUse: tool_use_id (bez niego
   *  `#nazwa narzędzia`) → chwila początku. */
  private readonly tools = new Map<string, Map<string, number>>();
  /** requestId prośby o zgodę → sesja i klucz jej wpisu w `tools` (rozstrzygnięcie odświeża chwilę wpisu). */
  private readonly asks = new Map<string, { sid: string; key: string }>();

  constructor(private readonly now: () => number = Date.now) {}

  /** Udany wpis z zewnątrz w chwili `sentAt`. */
  markInput(sid: string, sentAt: number = this.now()): void {
    const k = sid.toLowerCase();
    const pending = this.foreign.get(k) ?? [];
    const seen = this.lastPrompt.get(k);
    // UserPromptSubmit tego wpisu przyszedł, zanim wpis wrócił z wynikiem: znacznik zostaje do następnego promptu.
    if (!(seen !== undefined && seen >= sentAt - SKEW_MS && seen <= sentAt + FOREIGN_SUBMIT_WINDOW_MS)) pending.push(sentAt);
    this.foreign.delete(k);
    this.foreign.set(k, pending);
    bounded(this.foreign);
  }

  /** Allow (albo odpowiedź) rozstrzygnięte z telefonu lub innego Maca. */
  markAllow(sid: string): void {
    const k = sid.toLowerCase();
    const pending = this.foreign.get(k) ?? [];
    this.foreign.delete(k);
    this.foreign.set(k, pending);
    bounded(this.foreign);
  }

  /** To zdarzenie `prompt` (obiekt, który za chwilę trafi do magazynu sesji) przyszło od procesu hooka swojej sesji,
   *  poza wywołaniem narzędzia. Zdejmie znacznik tylko ono, gdy dojdzie przez `onEvent`. */
  vouchEvent(ev: object): void {
    this.vouchedEvents.add(ev);
  }

  /** Poręczenie bezpośredniego wywołania `onPrompt(sid, at)` z tą samą chwilą (bez zdarzenia magazynu sesji). */
  vouch(sid: string, at: number): void {
    const k = sid.toLowerCase();
    const list = (this.vouched.get(k) ?? []).filter((t) => Math.abs(t - at) <= FOREIGN_SUBMIT_WINDOW_MS * 6).slice(-8);
    list.push(at);
    this.vouched.delete(k);
    this.vouched.set(k, list);
    bounded(this.vouched);
  }

  /** UserPromptSubmit sesji. `vouched`: czy usługa poręczyła to zdarzenie (z `onEvent`); brak = bezpośrednie
   *  wywołanie, poręczone przez `vouch(sid, at)` z tą samą chwilą. */
  onPrompt(sid: string, at: number = this.now(), vouched?: boolean): void {
    const k = sid.toLowerCase();
    this.dropStaleTools(sid);
    if (at > (this.lastPrompt.get(k) ?? -Infinity)) { this.lastPrompt.delete(k); this.lastPrompt.set(k, at); bounded(this.lastPrompt); }
    let ok = vouched === true;
    if (vouched === undefined) {
      const v = this.vouched.get(k);
      const j = v ? v.indexOf(at) : -1;
      if (j >= 0) { v!.splice(j, 1); ok = true; }
    }
    const pending = this.foreign.get(k);
    if (!pending) return;
    const i = pending.findIndex((t) => at >= t - SKEW_MS && at <= t + FOREIGN_SUBMIT_WINDOW_MS);
    if (i >= 0) { pending.splice(i, 1); return; }
    // Prompt, którego żaden wpis z zewnątrz nie tłumaczy, zdejmuje znacznik tylko z poręczeniem usługi: lokalny
    // człowiek zaczął nową turę. Bez poręczenia (podrobione zdarzenie, prompt w trakcie narzędzia) znacznik zostaje.
    if (ok) this.foreign.delete(k);
  }

  /** PreToolUse albo prośba o zgodę na narzędzie: wywołanie trwa. */
  onToolStart(sid: string, id: string | null | undefined, tool?: string | null, requestId?: string | null): void {
    const k = sid.toLowerCase();
    const map = this.tools.get(k) ?? new Map<string, number>();
    const key = typeof id === "string" && id ? id : `#${tool ?? ""}`;
    map.delete(key);
    map.set(key, this.now());
    while (map.size > 64) map.delete(map.keys().next().value!);
    this.tools.delete(k);
    this.tools.set(k, map);
    bounded(this.tools);
    if (typeof requestId === "string" && requestId) {
      this.asks.delete(requestId);
      this.asks.set(requestId, { sid: k, key });
      bounded(this.asks);
    }
  }

  /** Prośba o zgodę rozstrzygnięta (odpowiedź z tablicy, w terminalu albo oddana do terminala): wywołanie trwa dalej,
   *  a jego wiek liczy się od tej chwili. */
  onToolResolved(requestId: string | null | undefined): void {
    if (typeof requestId !== "string" || !requestId) return;
    const ask = this.asks.get(requestId);
    if (!ask) return;
    this.asks.delete(requestId);
    const map = this.tools.get(ask.sid);
    if (!map || !map.has(ask.key)) return;
    map.delete(ask.key);
    map.set(ask.key, this.now());
  }

  /** PostToolUse / PostToolUseFailure: wywołanie skończone. Zdejmuje też wpis tego narzędzia bez tool_use_id (prośba
   *  o zgodę bez identyfikatora), którego inaczej nic poza Stop by nie zdjęło. */
  onToolEnd(sid: string, id: string | null | undefined, tool?: string | null): void {
    const map = this.tools.get(sid.toLowerCase());
    if (!map) return;
    if (typeof id === "string" && id) map.delete(id);
    map.delete(`#${tool ?? ""}`);
  }

  /** Wpisy trwających narzędzi sesji starsze niż `maxAgeMs` (przerwane bez PostToolUse i bez Stop) znikają. */
  dropStaleTools(sid: string, maxAgeMs: number = TOOL_STALE_MS): void {
    const map = this.tools.get(sid.toLowerCase());
    if (!map) return;
    const now = this.now();
    for (const [key, at] of [...map]) if (now - at > maxAgeMs) map.delete(key);
  }

  /** Czy sesja jest w trakcie wywołania narzędzia (PreToolUse bez PostToolUse). */
  toolRunning(sid: string | null | undefined): boolean {
    return !!sid && (this.tools.get(sid.toLowerCase())?.size ?? 0) > 0;
  }

  /** Koniec tury (Stop): licznik i koniec wywołań narzędzi tej tury; znacznik obcej tury zostaje. */
  onStop(sid: string): void {
    const k = sid.toLowerCase();
    this.done.set(k, (this.done.get(k) ?? 0) + 1);
    bounded(this.done);
    this.tools.delete(k);
  }

  /** Etap 4: this prompt of the session (at `at`) is a send from outside that already returned (a pending entry
   *  within the window). A send still under way is asked of InputService. */
  promptFromOutside(sid: string, at: number = this.now()): boolean {
    const pending = this.foreign.get(sid.toLowerCase());
    return !!pending && pending.some((t) => at >= t - SKEW_MS && at <= t + FOREIGN_SUBMIT_WINDOW_MS);
  }

  isForeign(sid: string | null): boolean {
    return !!sid && this.foreign.has(sid.toLowerCase());
  }

  /** Sesja wywołała trasę `/api/agent/*`. */
  noteUsed(sid: string): void {
    this.used.add(sid.toLowerCase());
    while (this.used.size > MAX_SESSIONS) this.used.delete(this.used.values().next().value!);
  }

  usedModularos(sid: string | null | undefined): boolean { return !!sid && this.used.has(sid.toLowerCase()); }
  turnsDone(sid: string | null | undefined): number { return sid ? this.done.get(sid.toLowerCase()) ?? 0 : 0; }

  /** Zdarzenie z magazynu sesji (prompt, narzędzia, Stop Claude'a i Codexa, koniec sesji). */
  onEvent(ev: { kind: string; sid?: string; at?: number; toolUseId?: string | null; toolName?: string | null; how?: string; requestId?: string } | null | undefined): void {
    if (!ev || typeof ev.sid !== "string") return;
    const k = ev.kind;
    // Poręczenie zdarzenia zużywa się przy pierwszym dojściu.
    if (k === "prompt") this.onPrompt(ev.sid, typeof ev.at === "number" ? ev.at : this.now(), this.vouchedEvents.delete(ev));
    else if (k === "tool.pre" || k === "decision.requested" || k === "permission.shown" || k === "codex.permission") {
      this.onToolStart(ev.sid, ev.toolUseId, ev.toolName, k === "decision.requested" ? ev.requestId : null);
    }
    else if (k === "decision.answered" || k === "decision.passthrough" || (k === "decision.resolved" && ev.how !== "disconnect")) this.onToolResolved(ev.requestId);
    else if (k === "tool.post") this.onToolEnd(ev.sid, ev.toolUseId, ev.toolName);
    else if (k === "stop" || k === "codex.stop") this.onStop(ev.sid);
    // Koniec tury bez Stop: błąd API, koniec sesji, przerwanie (Esc w oknie zgody, przerwanie Codexa).
    else if (k === "stop.failure" || k === "session.end" || k === "codex.interrupt" || (k === "decision.resolved" && ev.how === "disconnect")) this.tools.delete(ev.sid.toLowerCase());
  }
}

/** Tury tego procesu usługi. */
export const AGENT_TURNS = new AgentTurns();

/** Proces, który uruchomił hook sesji (`mc_ppid` z shima) → sesja z tego hooka. Najnowszy hook wygrywa, więc po
 *  `/clear` (SessionStart nowej sesji z tego samego procesu) pid wskazuje nową sesję, a nie tę z argv. */
export class HookPids {
  private readonly byPid = new Map<number, { sid: string; at: number }>();

  note(pid: unknown, sid: unknown, at: number): void {
    if (typeof pid !== "number" || !Number.isSafeInteger(pid) || pid <= 1) return;
    if (typeof sid !== "string" || !/^[0-9a-f-]{8,64}$/i.test(sid)) return;
    const prev = this.byPid.get(pid);
    if (prev && prev.at > at) return;
    this.byPid.delete(pid);
    this.byPid.set(pid, { sid, at });
    while (this.byPid.size > MAX_SESSIONS) this.byPid.delete(this.byPid.keys().next().value!);
  }

  sidOf(pid: number): string | null { return this.byPid.get(pid)?.sid ?? null; }
}

/** Hooki tego procesu usługi. */
export const AGENT_HOOK_PIDS = new HookPids();

// ── Drzewo procesów usługi ──────────────────────────────────────────────────────────────────────────────

const MAX_REMEMBERED = 4096;

/** Procesy uruchomione przez usługę (zadania Codexa z Multiplayera, Glauka, rutyny, sędzia — każde dziecko usługi
 *  i ich potomkowie). Każde odczytanie tabeli procesów zapisuje potomków usługi i przodków ich grup, więc proces, który
 *  potem stracił rodzica (osierocony, `ppid = 1`), dalej jest rozpoznawany: po zapisanym pidzie albo po grupie procesów
 *  założonej przez potomka usługi. Pid, którego tabela już nie pokazuje, wypada z zapisu (pid po ponownym użyciu nie
 *  należy do usługi). */
export class ServiceTree {
  private readonly pids = new Set<number>();
  private readonly groups = new Set<number>();
  private timer: ReturnType<typeof setInterval> | null = null;

  constructor(private readonly o: { selfPid: number; ps?: PsRun; roots?: () => number[] }) {}

  /** Obserwacja co `ms` (tylko proces demona). */
  start(ms = 2000): void {
    if (this.timer) return;
    this.timer = setInterval(() => { void this.read(); }, ms);
    this.timer.unref?.();
  }

  stop(): void { if (this.timer) clearInterval(this.timer); this.timer = null; }

  /** Jedno odczytanie tabeli; null = tabela niepełna albo błąd `ps`. */
  async read(): Promise<ProcRow[] | null> {
    let rows: ProcRow[];
    try { rows = await processTable(this.o.ps ?? runPs); } catch { return null; }
    this.record(rows);
    return rows;
  }

  private record(rows: ProcRow[]): void {
    const live = new Set(rows.map((r) => r.pid));
    for (const p of [...this.pids]) if (!live.has(p)) this.pids.delete(p);
    const self = this.o.selfPid;
    const selfRow = rows.find((r) => r.pid === self);
    const roots = [self, ...(this.o.roots?.() ?? []), ...this.pids];
    const tree = descendantsOf(rows, roots);
    for (const p of tree) if (p !== self && p > 1 && live.has(p)) this.pids.add(p);
    for (const r of rows) {
      if (!this.pids.has(r.pid)) continue;
      // Grupa założona przez potomka usługi (np. zadanie Codexa startuje jako lider własnej grupy). Grupa samej usługi
      // liczy się tylko wtedy, gdy usługa jest jej liderem (inaczej należałaby do niej aplikacja i jej inne dzieci).
      if (r.pgid > 1 && (r.pgid !== selfRow?.pgid || selfRow?.pgid === self)) this.groups.add(r.pgid);
    }
    for (const root of this.o.roots?.() ?? []) if (root > 1) this.groups.add(root);
    while (this.pids.size > MAX_REMEMBERED) this.pids.delete(this.pids.values().next().value!);
    while (this.groups.size > MAX_REMEMBERED) this.groups.delete(this.groups.values().next().value!);
  }

  /** Czy klient (pid i jego łańcuch przodków) pochodzi od usługi; null = świeża tabela niedostępna (fail-closed). */
  async spawned(pid: number, chain: readonly number[]): Promise<boolean | null> {
    const self = this.o.selfPid;
    if (pid === self || chain.includes(self)) return true;
    const rows = await this.read();
    if (!rows) return null;
    const byPid = new Map(rows.map((r) => [r.pid, r]));
    for (const p of [pid, ...chain]) {
      if (p <= 1) continue;
      if (this.pids.has(p)) return true;
      const row = byPid.get(p);
      if (row && this.groups.has(row.pgid)) return true;
    }
    return false;
  }
}

// ── Polecenie tego pakietu ───────────────────────────────────────────────────────────────────────────────

const NODE_REL = "/Contents/Helpers/node";
const CLI_REL = "/Contents/Resources/daemon/modularos.cjs";
const DAEMON_DIR_REL = "/Contents/Resources/daemon";

/** Pakiet aplikacji usługi z jej własnego skryptu (`process.argv[1]` = `<pakiet>/Contents/Resources/daemon/dockd.cjs`);
 *  null = usługa nie biegnie z pakietu (testy, wtyczka) — wtedy żaden klient nie jest „poleceniem tego pakietu”. */
export async function ownPackage(script: string | undefined = process.argv[1], realpath: (p: string) => Promise<string | null> = safeRealpath): Promise<string | null> {
  if (!script) return null;
  const real = await realpath(script);
  if (!real) return null;
  const dir = dirname(real);
  if (!dir.endsWith(DAEMON_DIR_REL)) return null;
  return dir.slice(0, -DAEMON_DIR_REL.length);
}

export async function safeRealpath(p: string): Promise<string | null> {
  try { return await fsRealpath(p); } catch { return null; }
}

const HOOK_REL = "/Contents/Resources/daemon/dock-hook.cjs";

/** argv klienta (`ps args`) to `<A>/Contents/Helpers/node <B>/Contents/Resources/daemon/modularos.cjs …`, gdzie A i B po
 *  rozwinięciu dowiązań są tym samym pakietem co usługa. Porównania z ciałem żądania nie ma: liczy się tylko proces. */
export async function isOwnCommand(args: string, pkg: string | null, realpath: (p: string) => Promise<string | null> = safeRealpath): Promise<boolean> {
  return isOwnScript(args, pkg, CLI_REL, realpath);
}

/** To samo dla shima hooków tego pakietu (`<pakiet>/Contents/Resources/daemon/dock-hook.cjs`). */
export async function isOwnHookShim(args: string, pkg: string | null, realpath: (p: string) => Promise<string | null> = safeRealpath): Promise<boolean> {
  return isOwnScript(args, pkg, HOOK_REL, realpath);
}

async function isOwnScript(args: string, pkg: string | null, scriptRel: string, realpath: (p: string) => Promise<string | null>): Promise<boolean> {
  if (!pkg || typeof args !== "string") return false;
  const n = args.indexOf(`${NODE_REL} `);
  if (n <= 0) return false;
  const nodePath = args.slice(0, n + NODE_REL.length);
  const rest = args.slice(n + NODE_REL.length + 1);
  const c = rest.indexOf(scriptRel);
  if (c <= 0) return false;
  const cliPath = rest.slice(0, c + scriptRel.length);
  const after = rest.slice(c + scriptRel.length);
  if (after !== "" && !after.startsWith(" ")) return false;
  // Skrypt stoi zaraz po node (bez opcji node w rodzaju `-e`), obie ścieżki bezwzględne i jednoznaczne: człon
  // zaczynający się po spacji od `/` albo `-` mógłby być osobnym argumentem, który `ps` skleja z resztą.
  for (const p of [nodePath, cliPath]) if (!p.startsWith("/") || p.includes(" /") || p.includes(" -")) return false;
  const [rn, rc, rp] = await Promise.all([realpath(nodePath), realpath(cliPath), realpath(pkg)]);
  if (!rn || !rc || !rp) return false;
  return rn === rp + NODE_REL && rc === rp + scriptRel;
}

// ── Zbieranie faktów ─────────────────────────────────────────────────────────────────────────────────────

export interface GatherDeps {
  /** Tabela procesów po identyfikacji (peer guard odświeża ją, gdy nie zna pidu klienta). */
  procs(): Pick<PeerProcTable, "get" | "ancestors"> | undefined;
  /** Pakiet aplikacji usługi (rozwinięty); null = nieznany. */
  ownPackage(): Promise<string | null>;
  realpath?: (p: string) => Promise<string | null>;
  tree: Pick<ServiceTree, "spawned">;
  /** Sesje żywego procesu agenta (rdzeń: hooki, feed `claude agents`, terminal, Codex w terminalu, argv); pierwsza
   *  = najpewniejsza. Pusta lista albo null = nieznana. */
  sessionForPid(pid: number): string | readonly string[] | null;
  turns: Pick<AgentTurns, "isForeign">;
  switchOn(): boolean;
}

/** Aplikacje terminala i procesy, pod którymi pracuje człowiek przy terminalu. Ścieżka procesu musi zawierać pakiet
 *  znanej aplikacji (`/<Nazwa>.app/Contents/`); katalog pakietu nie jest zawężony, bo terminale leżą także
 *  w `~/Applications`, w katalogu JetBrains Toolbox, w `/nix/store` i na dyskach zewnętrznych. Pakiet w katalogu
 *  tymczasowym się nie liczy (`TEMP_DIR_RE`).
 *
 *  Znane ograniczenie: asystenci AI wbudowani w IDE (i pakiety edytora wykonujące polecenia) mają nad sobą pakiet IDE,
 *  więc ich polecenie bez rozpoznanego agenta w łańcuchu przechodzi R2 jak polecenie człowieka. Zmian `exposes`
 *  broni wtedy pytanie aplikacji. */
const TERMINAL_APP_RE = new RegExp("/(?:Terminal|iTerm2?|Warp|Ghostty|kitty|Alacritty|WezTerm|Hyper|Tabby|Rio"
  + "|Visual Studio Code(?: - Insiders)?|Code|Cursor|Windsurf|Zed|VSCodium"
  // IDE JetBrains z wariantami nazwy pakietu (spacja i wydanie albo wersja: „PyCharm CE”, „IntelliJ IDEA Ultimate”,
  // „Android Studio Preview”, „GoLand 2024.3”), Fleet, Nova i Emacs (vterm, shell). Inna litera po nazwie się nie liczy.
  + "|(?:IntelliJ IDEA|PyCharm|WebStorm|GoLand|CLion|RubyMine|PhpStorm|Rider|DataGrip|Android Studio)"
  + "(?: (?:CE|Community|Professional|Ultimate|Edition|EAP|Preview|Beta|Canary|\\d{4}\\.\\d+(?:\\.\\d+)?)){0,3}"
  + "|Fleet|Nova|Emacs"
  + ")\\.app/Contents/", "i");
/** Katalogi tymczasowe (także po rozwinięciu `/tmp` i `$TMPDIR`) i ścieżki z członem `.` albo `..`. */
const TEMP_DIR_RE = /^\/(?:private\/)?(?:tmp|var\/folders)(?:\/|$)|\/\.\.?(?:\/|$)/i;
const TERMINAL_COMMS: ReadonlySet<string> = new Set(["tmux", "screen", "zellij", "sshd", "sshd-session", "mosh-server"]);

/** Proces łańcucha to aplikacja terminala, multiplekser albo serwer ssh. */
export function terminalInProc(p: Pick<ProcInfo, "exe" | "comm">): boolean {
  return (TERMINAL_APP_RE.test(p.exe) && !TEMP_DIR_RE.test(p.exe)) || TERMINAL_COMMS.has(p.comm.replace(/:.*$/, ""));
}

const LOGIN_FLAGS: ReadonlySet<string> = new Set(["-l", "--login", "-il", "-li"]);
const LOGIN_SHELL_FLAGS: ReadonlySet<string> = new Set([...LOGIN_FLAGS, "-i"]);

/** Proces łańcucha to powłoka logowania bez polecenia (`-zsh`: tak terminal i `login` uruchamiają powłokę człowieka;
 *  `zsh -l`, `zsh --login`, `bash -l -i` pod dowolną ścieżką: tak robią terminale IDE) albo `login`. Flaga `-l`
 *  z poleceniem (`zsh -l -c …`) się nie liczy: tak może wystartować każdy skrypt. Postać z flagą liczy się tylko
 *  wtedy, gdy ta powłoka ma terminal sterujący i jej rodzicem nie jest launchd: osierocony proces może uruchomić
 *  `zsh -l` z poleceniem na stdin (`printf … | zsh -l`), a terminal IDE uruchamia ją jako własne dziecko z tty. */
export function loginShellInProc(p: Pick<ProcInfo, "args" | "comm" | "tty" | "ppid">): boolean {
  const args = p.args.trim();
  if (/^-[A-Za-z0-9_.+-]+$/.test(args) || p.comm === "login") return true;
  const [bin, ...flags] = args.split(/\s+/);
  return /^(?:\/\S*\/)?(?:zsh|bash)$/.test(bin) && flags.length > 0 && flags.length <= 3
    && flags.every((f) => LOGIN_SHELL_FLAGS.has(f)) && flags.some((f) => LOGIN_FLAGS.has(f))
    && !!p.tty && p.ppid !== 1;
}

/** Fakty o wołającym. Nigdy nie odrzuca: wyjątek = fakt, który odmawia. */
export async function gatherCallerFacts(route: AgentRoute, peer: PeerInfo, d: GatherDeps): Promise<CallerFacts> {
  const facts: CallerFacts = { route, peer, ownCommand: false, serviceSpawned: null, sid: null, sids: [], agent: null, agentUnknown: false,
    tty: false, terminalApp: false, loginShell: false, foreignTurn: false, switchOn: false };
  try { facts.switchOn = d.switchOn() === true; } catch { facts.switchOn = false; }
  if (peer.remote || peer.kind === "unknown" || typeof peer.pid !== "number") return facts;
  const pid = peer.pid;
  const table = d.procs();
  const me = table?.get(pid);
  const chain = me ? [pid, ...(table?.ancestors(pid).map((p) => p.pid) ?? [])] : [pid, ...(peer.chain ?? []).filter((p) => p !== pid)];
  try {
    const pkg = await d.ownPackage();
    facts.ownCommand = !!me && await isOwnCommand(me.args, pkg, d.realpath ?? safeRealpath);
  } catch { facts.ownCommand = false; }
  try { facts.serviceSpawned = await d.tree.spawned(pid, chain); } catch { facts.serviceSpawned = null; }
  const sids: string[] = [];
  const add = (s: unknown) => {
    if (typeof s === "string" && s && !sids.some((x) => x.toLowerCase() === s.toLowerCase())) sids.push(s);
  };
  // Każdy agent w łańcuchu i jego sesje (wszystkie źródła; argv na końcu, bo po /clear niesie starą sesję). Najbliższy
  // daje `agent` i `sid`. Zagnieżdżony agent dziedziczy znacznik obcej tury agenta, który go uruchomił.
  let inChain = false;
  if (me && table) {
    facts.tty = !!me.tty;
    const procs = [me, ...table.ancestors(pid)];
    facts.terminalApp = procs.some((p) => { try { return terminalInProc(p); } catch { return false; } });
    facts.loginShell = procs.some((p) => { try { return loginShellInProc(p); } catch { return false; } });
    let below: { pid: number; ppid: number; agent: "claude" | "codex" } | null = null;
    for (const p of procs) {
      const a = agentInProc(p);
      if (!a) continue;
      const nearest = !inChain;
      inChain = true;
      if (nearest) facts.agent = a;
      const own: string[] = [];
      try {
        const got = d.sessionForPid(p.pid);
        for (const s of typeof got === "string" ? [got] : got ?? []) if (typeof s === "string" && s) own.push(s);
      } catch { /* brak sesji odmawia niżej (R2) */ }
      if (nearest && peer.agentSid && peer.agent === a) own.push(peer.agentSid);
      for (const s of own) add(s);
      // Proces-opakowanie tego samego agenta, którego bezpośrednim dzieckiem jest agent poniżej (np. node z paczką
      // claude-code nad binarką): jedna sesja, więc brak własnej nie jest nieznanym agentem.
      const wrapper = !!below && below.ppid === p.pid && below.agent === a;
      if (!own.length && !wrapper) facts.agentUnknown = true;
      below = { pid: p.pid, ppid: p.ppid, agent: a };
    }
  }
  if (!inChain && peer.kind === "agent") {
    // Agent rozpoznany tylko po środowisku (CLAUDECODE, CLAUDE_CODE_ENTRYPOINT, MC_MP_CODEX_TASK, MC_MP_AGENT_TASK): proces stracił
    // łańcuch do agenta (polecenie w tle po końcu powłoki narzędzia) albo tabela go nie zna. Sesji nie ma skąd wziąć,
    // więc R2 odmawia. `MC_MP_CODEX_TASK=1` ustawia wyłącznie usługa dla zadania Codexa z Multiplayera.
    facts.agent = peer.agent ?? "claude";
    facts.agentUnknown = true;
    if (me && table && peer.agent === "codex") facts.serviceSpawned = true;
  }
  facts.sids = sids;
  facts.sid = sids[0] ?? null;
  try { facts.foreignTurn = sids.some((s) => d.turns.isForeign(s)); } catch { facts.foreignTurn = true; }
  return facts;
}

/** Najstarszy wiek (s) procesu w łańcuchu hooka: polecenie hooka ma limit 5 s, więc starszy proces nie jest hookiem. */
export const HOOK_CHAIN_MAX_AGE_SEC = 5;
const LAUNCHER_ARGS_RE = /^\/bin\/sh (\/.+\/dock-hook\.sh)( --observe --agent (claude|codex) --port \d{1,5})$/;
/** Jedna powłoka, przez którą agent może uruchamiać polecenie hooka: sh, bash, zsh albo dash pod dowolną ścieżką
 *  (także `/usr/bin/env bash`), z `-c`, `-lc` albo `-ic`. Jak agent uruchamia polecenia hooków, nie widać z tej
 *  strony, więc rodzaj powłoki nie jest zawężony; zawężone jest jej polecenie. */
const HOOK_SHELL_RE = /^(?:\/usr\/bin\/env )?(?:\/[^\s]*\/)?(?:sh|bash|zsh|dash) -[li]?c /;

/** Łańcuch od shima (pierwszy) do procesu tuż pod agentem: shim, nad nim launcher hooków (`/bin/sh <dir>/dock-hook.sh
 *  --observe --agent <agent> …` z tymi samymi argumentami co shim), nad nim najwyżej jedna powłoka (`HOOK_SHELL_RE`),
 *  której polecenie to dokładnie polecenie hooka (`MC_DOCK=2 /bin/sh <dir>/dock-hook.sh …`; porównanie po podziale
 *  jak w sh, więc ścieżka w cudzysłowie, ze spacją albo apostrofem, też pasuje). Każdy z nich młodszy niż limit hooka.
 *  `agent` = agent nad łańcuchem: `--agent` launchera musi być tym samym agentem. Powłoka narzędzia (inne polecenie),
 *  druga powłoka, zadanie w tle albo proces starszy niż kilka sekund w łańcuchu = false. Narzędzie, które wpisze
 *  dokładnie polecenie hooka, przejdzie ten test; sprawdzenie trwającego wywołania narzędzia chroni wtedy tylko po
 *  prośbie o zgodę (żadna tabela hooków nie instaluje PreToolUse), a przed zmianą `exposes` chroni pytanie aplikacji. */
export function hookLaunchChain(procs: readonly Pick<ProcInfo, "args" | "elapsedSec">[], agent?: "claude" | "codex"): boolean {
  if (procs.length < 2 || procs.length > 3) return false;
  if (!procs.every((p) => typeof p.elapsedSec === "number" && p.elapsedSec >= 0 && p.elapsedSec <= HOOK_CHAIN_MAX_AGE_SEC)) return false;
  const [shim, launcher, shell] = procs;
  const m = LAUNCHER_ARGS_RE.exec(launcher.args);
  if (!m || !shim.args.endsWith(`/dock-hook.cjs${m[2]}`)) return false;
  if (agent !== undefined && m[3] !== agent) return false;
  if (!shell) return true;
  const c = HOOK_SHELL_RE.exec(shell.args);
  if (!c) return false;
  const got = shellSplit(shell.args.slice(c[0].length));
  const want = ["MC_DOCK=2", "/bin/sh", m[1], ...m[2].trim().split(" ")];
  return !!got && got.length === want.length && got.every((w, i) => w === want[i]);
}

/** Czy UserPromptSubmit sesji `sid` może zdjąć znacznik obcej tury. Klient żądania to proces agenta, którego sesje
 *  obejmują `sid` (hook http: Claude Code wysyła zdarzenie sam), albo shim hooków tego pakietu (argv jak w R3), który
 *  uruchomił launcher hooków wprost pod takim agentem (hook przez polecenie: tylko Codex, bo Claude Code wysyła prompt
 *  wyłącznie hookiem http; `--agent` launchera = ten agent; `hookLaunchChain`). Do tego
 *  sesja nie jest w trakcie wywołania narzędzia: prawdziwy prompt człowieka nie pada w środku narzędzia, a polecenie
 *  z narzędzia, które podszywa się pod hook, pada właśnie tam. Wywołanie starsze niż `TOOL_STALE_MS` się nie liczy
 *  (przerwane narzędzie). Każdy brak pewności = false (znacznik zostaje). Heurystyka jak reszta werdyktu: twardą granicą zmian
 *  `exposes` jest pytanie aplikacji. */
export async function promptFromSessionHook(peer: PeerInfo, sid: string,
  d: Pick<GatherDeps, "procs" | "ownPackage" | "realpath" | "sessionForPid"> & { turns: Pick<AgentTurns, "toolRunning" | "dropStaleTools"> }): Promise<boolean> {
  try {
    if (typeof sid !== "string" || !sid) return false;
    d.turns.dropStaleTools(sid);
    if (d.turns.toolRunning(sid)) return false;
    if (peer.remote || peer.kind !== "agent" || typeof peer.pid !== "number") return false;
    const table = d.procs();
    const me = table?.get(peer.pid);
    if (!me || !table) return false;
    const procs = [me, ...table.ancestors(peer.pid)];
    const at = procs.findIndex((p) => agentInProc(p) !== null);
    if (at < 0) return false;
    const agent = agentInProc(procs[at])!;
    // Claude Code wysyła UserPromptSubmit wyłącznie hookiem http z własnego procesu (CLAUDE_TABLE): shim pod Claude'em
    // to zawsze polecenie z narzędzia (np. `exec /bin/sh <dir>/dock-hook.sh …` z podrobionym zdarzeniem na stdin).
    if (at > 0 && agent === "claude") return false;
    if (at > 0 && !await isOwnHookShim(me.args, await d.ownPackage(), d.realpath ?? safeRealpath)) return false;
    if (at > 0 && !hookLaunchChain(procs.slice(0, at), agent)) return false;
    const got = d.sessionForPid(procs[at].pid);
    const list = typeof got === "string" ? [got] : got ?? [];
    return list.some((s) => typeof s === "string" && s.toLowerCase() === sid.toLowerCase());
  } catch { return false; }
}
