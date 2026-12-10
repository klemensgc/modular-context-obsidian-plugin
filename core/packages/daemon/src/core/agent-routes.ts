/** Trasy polecenia `modularos` (kontrakt N17 §5): `GET /api/agent/state`, `POST /api/agent/change`,
 *  `POST /api/agent/show`, `GET /api/agent/log`. Tylko 127.0.0.1, nagłówek `X-MC-Dock: 1`, bez `Origin`.
 *
 *  Każda trasa, także odczyt, przechodzi werdykt (agent-verdict.ts). Usługa niczego nie odczytuje ani nie zmienia
 *  sama: `state` i `log` czytają przez `app.read` i `app.log`, `change` wysyła jedną ramkę `app.do` z całą paczką
 *  i czeka na wynik aplikacji (do 135 s), `show` wysyła `app.show`. Ramki idą wyłącznie do hosta `moduleone` o pid
 *  nadzorcy (`HostRegistry.appHost`); brak takiego hosta = `no-app`, aplikacja bez `app.*` = `old-app`.
 *
 *  Odpowiedź hosta nie jest dowodem bezpieczeństwa: do odpowiedzi przechodzą wyłącznie pola z kontraktu, wartość
 *  `secret` tylko jako `set` / `not set`, wartość `personal` tylko przy jawnie podanym kluczu `state?keys=`, nigdy
 *  w dzienniku ani w `undo`. Powód (`reason`) spoza zamkniętej listy zamienia wynik na `failed`. Wynik `failed` niesie
 *  przyczynę (`cause`) wyłącznie z zamkniętej listy `AGENT_CAUSES`; inna wartość od aplikacji przepada.
 *
 *  Klucze `session.*` działają wyłącznie na sesji, która woła polecenie. Cel to sesja z werdyktu (`facts.sid`; R2
 *  odmawia agentowi bez sesji), nigdy pole z ciała żądania. Pełna sesja jedzie do aplikacji (`from.sid`) tylko w ramkach
 *  z takimi kluczami: zmiana w `app.do`, odczyt w osobnym `app.read` z `from`. Pozostałe ramki mają kształt jak przed
 *  `session.*`, więc aplikacja sprzed tych kluczy dalej obsługuje resztę polecenia. Wołający bez rozpoznanej sesji
 *  (człowiek w Terminalu) dostaje odmowę `no-session`.
 *
 *  Klucze i ekrany dodane po pierwszej aplikacji z `app.*` (`isLateKey`, `LATE_SCREENS`: środowisko pracy `mac.*`, pole
 *  „+” `plus.*`, stan Tailscale i nasłuchu, ekrany `tailscale` i `add-folder`) jadą osobną ramką: aplikacja sprzed nich
 *  odrzuca całą ramkę z nieznanym kluczem, więc wtedy te klucze zostają bez wartości (sam taki odczyt, zmiana albo ekran
 *  = `old-app`), a reszta polecenia działa jak dotąd. `problems` liczy usługa z odczytanych wartości i przełącznika
 *  (`stateProblems`), same id z zamkniętej listy. */
import { randomUUID } from "node:crypto";
import type { IncomingMessage, ServerResponse } from "node:http";
import { HOST_APP_REASONS, HOST_RPC_TIMEOUT_MS, type HostAppCaller, type HostCmdValue } from "@mc/shared";
import { OPS, findOp, needsAsk, parseAgentChange } from "../agent-ops/ops";
import { AGENT_ROUTES, GUIDE_STEPS, isLateKey, isSessionKey, knownCause, LATE_SCREENS, REPORT_CODE_PATTERN, REPORT_KINDS, REPORT_TEXT_MAX, stateProblems, TAILSCALE_APP_FRESH_MS, TAILSCALE_APP_WAIT_MS, type AgentEventCaller, type GuideStep, type TailscaleChecked, type AgentChangePair, type AgentChangeResult, type AgentLogEntry, type AgentOp, type AgentOpsList, type AgentRefusal } from "../agent-ops/wire";
import type { AgentReportClosed, AgentReportCommitted, AgentReportPrepared, AgentReportTicket } from "../telemetry/service";
import { agentOpProps, guideStepProps, type GuideModes } from "../telemetry/agent-report";
import { GUIDE_FOLDER } from "./guide-bash-guard";
import type { AppHost, AppReply } from "../hosts";
import { agentVerdict, gatherCallerFacts, type AgentRoute, type AgentTurns, type GatherDeps } from "./agent-verdict";
import type { PeerInfo } from "./peer-guard";
import { AGENT_ASK_ROUTES, askRoute, type AgentAskBridge } from "./agent-ask-routes";
import type { TypedAsks } from "../multiplayer/ask-typed";

export const AGENT_ROUTE_PREFIX = "/api/agent/";
/** Najwięcej `show` na minutę (wszyscy wołający razem). */
export const AGENT_SHOW_PER_MIN = 3;
const BODY_MAX = 16 * 1024;
const LOG_MAX = 200;
const VALUE_MAX = 400;
const UNDO_MAX = 600;

/** Zdanie i następny krok dla każdej odmowy (stderr polecenia: `modularos: <zdanie>`, `next: <krok>`). */
export const AGENT_REFUSAL_TEXT: Readonly<Record<AgentRefusal, { sentence: string; next: string }>> = Object.freeze({
  "remote": { sentence: "this works only on this Mac, not from a phone or another Mac.", next: "the person runs the command on this Mac." },
  "unknown-caller": { sentence: "modularOS could not tell which program asked.", next: "run the command again." },
  "use-command": { sentence: "only the modularos command may do this.", next: "run modularos guide." },
  "service-spawned": { sentence: "programs that modularOS started may not change modularOS.", next: "the person runs the command in their own session." },
  "foreign-turn": { sentence: "this turn came from a phone, another Mac or another person, so it may not use modularOS.", next: "the person types a new prompt in this session first." },
  "switch-off": { sentence: "agents may not change modularOS on this Mac right now.", next: "the person can turn it on in Settings… > Agents > \"Let agents change modularOS\"." },
  "agent-value": { sentence: "an agent may not set this value.", next: "the person changes it in modularOS." },
  "bad-key": { sentence: "there is no such setting or action.", next: "run modularos list." },
  "bad-value": { sentence: "this value is not allowed here.", next: "run modularos list." },
  "one-exposes": { sentence: "a change that opens this Mac to others goes alone.", next: "run it as its own modularos set." },
  "cooling-down": { sentence: "the person said not now a moment ago.", next: "wait ten minutes, or ask the person." },
  "busy": { sentence: "modularOS is busy with another question.", next: "try again in a minute." },
  "no-notch": { sentence: "the widget at the top of the screen is off, so modularOS cannot ask.", next: "the person turns the widget on in Settings… > Notch." },
  "no-app": { sentence: "modularOS is not running.", next: "the person opens modularOS." },
  "old-app": { sentence: "this modularOS is too old for the command.", next: "the person updates modularOS." },
  "no-session": { sentence: "this works only from an agent session that modularOS knows.", next: "run it from your Claude or Codex session." },
  "pin-limit": { sentence: "five sessions are already pinned.", next: "the person unpins one in modularOS." },
  "reports-off": { sentence: "usage reports are off on this Mac, so an agent may not send a report.", next: "the person sends it with \"Report a problem…\" in modularOS." },
  "reports-inactive": { sentence: "this build of modularOS sends nothing, so no report can be sent from it.", next: "tell the person; \"Report a problem…\" in this build only copies the text." },
  "reports-not-ready": { sentence: "modularOS is not ready to send reports yet; nothing was sent.", next: "try again in a moment." },
  "report-limit": { sentence: "agents already sent 3 reports this hour or 10 today.", next: "the person sends it with \"Report a problem…\" in modularOS." },
});

/** Status HTTP odmowy. */
function refusalStatus(r: AgentRefusal): number {
  switch (r) {
    case "bad-key": case "bad-value": case "one-exposes": case "agent-value": return 400;
    case "cooling-down": case "busy": case "no-notch": case "pin-limit": case "report-limit": return 409;
    case "no-app": case "old-app": return 503;
    default: return 403;
  }
}

/** Powody aplikacji, które są odmową trasy (reszta zamkniętej listy = wynik bez zmian). */
const REASON_REFUSAL: Readonly<Record<string, AgentRefusal>> = Object.freeze({
  "switch-off": "switch-off", "bad-key": "bad-key", "bad-value": "bad-value", "agent-value": "agent-value",
  "one-exposes": "one-exposes", "cooling-down": "cooling-down", "queue-full": "busy", "no-session": "no-session",
  "pin-limit": "pin-limit",
});
const REASONS: ReadonlySet<string> = new Set(HOST_APP_REASONS);
const CHANGE_RESULTS: ReadonlySet<string> = new Set<AgentChangeResult>(["applied", "declined", "timeout", "busy", "no-notch", "failed"]);
const SHOW_RESULTS: ReadonlySet<string> = new Set(["shown", "declined", "failed"]);
const AGENTS: ReadonlySet<string> = new Set(["claude", "codex", "terminal"]);

/** Zgłoszenia agenta i zdarzenia o przebiegu (telemetria usługi). Brak = `report` odmawia `reports-inactive`, `mark`
 *  i zmiany nie zostawiają zdarzeń. */
export interface AgentReportsDeps {
  /** Świeża migawka stanu przed składaniem zgłoszenia. */
  refresh?(): Promise<void>;
  prepare(i: { kind: string; text: string; entry: "guide" | "agent"; app: { app_version?: string; build?: number } }): AgentReportPrepared;
  commit(t: AgentReportTicket): Promise<AgentReportCommitted>;
  /** Zdarzenie o przebiegu (tylko przy włączonych raportach użycia). */
  flow(event: "agent_op_finished" | "guide_step_marked", props: Record<string, string>): boolean;
  modes: GuideModes;
}

/** Klucz, pod którym aplikacja przyjmuje zgłoszenie agenta (ramka `app.do`, wartość = numer) i zapisuje ślad. */
export const REPORT_KEY = "about.report";
/** Limit czekania na zgodę aplikacji na zgłoszenie (bez pytania, sama kontrola i zapis śladu). */
export const REPORT_APP_WAIT_MS = 5_000;

export interface AgentRoutesDeps extends GatherDeps {
  identify(req: IncomingMessage): Promise<PeerInfo>;
  /** Host `moduleone` o pid nadzorcy; null = `no-app`. */
  app(): AppHost | null;
  turns: AgentTurns;
  /** Nazwa folderu sesji (do 24 znaków pokaże aplikacja); "" = nieznana. */
  folderOf(sid: string | null): string;
  version(): { version: string; build: string };
  now?: () => number;
  /** Limit czekania na `app.do` (ms); domyślnie HOST_RPC_TIMEOUT_MS["app.do"]. */
  doWaitMs?: number;
  /** Klasy zdarzeń (bez treści, wartości i ścieżek). */
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
  /** Reguły werdyktu pominięte (wyłącznie test mutacyjny). */
  disabledRules?: ReadonlySet<string>;
  /** Limit czekania aplikacji na odczyt Tailscale (ms); domyślnie `TAILSCALE_APP_WAIT_MS`. Testy. */
  tailscaleWaitMs?: number;
  list?: AgentOpsList;
  reports?: AgentReportsDeps;
  /** Etap 4, `/ask`: the kept texts of typed `/ask` (`TypedAsks`), the Multiplayer side (null = Multiplayer not
   *  running) and whether an outside send to a session is under way (InputService). Absent = the ask routes answer
   *  `off`. */
  typed?: TypedAsks;
  askBridge?: () => AgentAskBridge | null;
  inputBusy?: (sid: string) => boolean;
}

function send(res: ServerResponse, status: number, data: unknown): void {
  if (res.headersSent || res.writableEnded) return;
  const body = JSON.stringify(data);
  res.writeHead(status, { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", "content-length": Buffer.byteLength(body) });
  res.end(body);
}

/** `limit: "per-minute"` = odmowa z limitu `show` samej usługi (nie z decyzji człowieka ani z aplikacji). */
function refuse(res: ServerResponse, r: AgentRefusal, extra: { limit?: "per-minute" } = {}): void {
  const t = AGENT_REFUSAL_TEXT[r];
  send(res, refusalStatus(r), { ok: false, error: r, sentence: t.sentence, next: t.next, ...extra });
}

function readBody(req: IncomingMessage): Promise<string | null> {
  return new Promise((resolve) => {
    const parts: Buffer[] = [];
    let size = 0;
    let done = false;
    const finish = (v: string | null) => { if (!done) { done = true; resolve(v); } };
    req.on("data", (c: Buffer) => {
      size += c.length;
      if (size > BODY_MAX) { finish(null); req.resume(); return; }
      parts.push(c);
    });
    req.on("end", () => finish(Buffer.concat(parts).toString("utf8")));
    req.on("error", () => finish(null));
  });
}

/** Wartość z odczytu aplikacji, jaką wolno wydać; null = pominięta. */
function safeValue(op: AgentOp, v: unknown, explicit: boolean): string | null {
  if (typeof v !== "string") return null;
  if (op.kind === "do") return null;
  if (op.value === "secret" || op.class === "secret") return v === "set" || v === "not set" ? v : null;
  if (op.value === "personal" && !explicit) return null;
  if (op.type === "enum") return (op.values ?? []).includes(v) ? v : null;
  if (op.type === "int") return /^-?\d{1,15}$/.test(v) ? v : null;
  if (/[\u0000-\u001f\u007f]/.test(v) || v.length > VALUE_MAX) return null;
  return v;
}

/** Ten sam kształt co `undo:` renderu: `modularos set k=v …` tylko z kluczami paczki o wartości `plain`. */
function safeUndo(undo: unknown, key: string, list: AgentOpsList): string | undefined {
  if (typeof undo !== "string" || undo.length > UNDO_MAX || /[\u0000-\u001f\u007f`$;|&<>]/.test(undo)) return undefined;
  const op = findOp(key, list);
  if (!op || op.value === "personal" || op.value === "secret" || op.class === "secret") return undefined;
  if (!undo.startsWith("modularos set ")) return undefined;
  for (const pair of undo.slice("modularos set ".length).split(" ")) {
    const i = pair.indexOf("=");
    const o = i > 0 ? findOp(pair.slice(0, i), list) : undefined;
    if (!o || o.kind !== "set" || o.value === "personal" || o.value === "secret") return undefined;
  }
  return undo;
}

/** Trasa `/api/agent/*`: false = to nie jest trasa agenta (obsłuży ją reszta serwera). */
export async function handleAgentRoute(req: IncomingMessage, res: ServerResponse, url: URL, d: AgentRoutesDeps): Promise<boolean> {
  if (!url.pathname.startsWith(AGENT_ROUTE_PREFIX)) return false;
  const list = d.list ?? OPS;
  // Etap 4: `people` and `ask` (reads for the verdict: the switch R6 does not apply).
  const askKind: keyof typeof AGENT_ASK_ROUTES | null =
    url.pathname === AGENT_ASK_ROUTES.people && req.method === "GET" ? "people"
      : url.pathname === AGENT_ASK_ROUTES.ask && req.method === "POST" ? "ask"
        : url.pathname === AGENT_ASK_ROUTES.wait && req.method === "GET" ? "wait"
          : url.pathname === AGENT_ASK_ROUTES.detach && req.method === "POST" ? "detach" : null;
  const route: AgentRoute | "report" | "mark" | "ask" | null = askKind ? "ask" :
    url.pathname === AGENT_ROUTES.state && req.method === "GET" ? "state"
      : url.pathname === AGENT_ROUTES.log && req.method === "GET" ? "log"
        : url.pathname === AGENT_ROUTES.change && req.method === "POST" ? "change"
          : url.pathname === AGENT_ROUTES.show && req.method === "POST" ? "show"
            : url.pathname === AGENT_ROUTES.report && req.method === "POST" ? "report"
              : url.pathname === AGENT_ROUTES.mark && req.method === "POST" ? "mark" : null;
  if (!route) { send(res, 404, { ok: false, error: "not-found" }); return true; }
  // Strona z innego źródła nie wyśle tego nagłówka bez preflightu, a serwer preflightów nie obsługuje.
  if (req.headers.origin !== undefined || req.headers["x-mc-dock"] !== "1") { send(res, 403, { ok: false, error: "forbidden" }); return true; }
  const posted = route === "change" || route === "show" || route === "report" || route === "mark" || askKind === "ask" || askKind === "detach";
  if (posted) {
    if (!/^application\/json(?:\s*;|$)/i.test(String(req.headers["content-type"] ?? ""))) { send(res, 403, { ok: false, error: "forbidden" }); return true; }
  }
  // Identyfikacja startuje od razu (połączenie jest otwarte, póki klient czeka), równolegle z czytaniem ciała.
  const peerP = d.identify(req).catch((): PeerInfo => ({ pid: null, kind: "unknown", reason: "lsof-error" }));
  const raw = posted ? await readBody(req) : "";
  const peer = await peerP;
  if (req.socket.destroyed) return true;
  // Zgłoszenie podlega przełącznikowi jak zmiana (R6); znacznik kroku jak odczyt.
  const facts = await gatherCallerFacts(route === "report" ? "change" : route === "mark" || route === "ask" ? "log" : route, peer, d);
  if (facts.sid) { try { d.turns.noteUsed(facts.sid); } catch { /* licznik jest dodatkiem */ } }
  const folderRaw = (() => { try { return d.folderOf(facts.sid); } catch { return ""; } })();
  const ev: OpEvent = { caller: facts.agent === null ? "other" : folderRaw === GUIDE_FOLDER ? "guide" : facts.agent, sid: facts.agent !== null ? sessionOf(facts.sid) : null };
  const verdict = agentVerdict(facts, d.disabledRules);
  if (verdict) {
    d.log?.("agent.refused", {
      route: route === "state" ? "state" : route === "log" ? "log" : route === "change" ? "change" : route === "show" ? "show" : route === "report" ? "report"
        : route === "ask" ? (askKind === "people" ? "people" : "ask") : "mark",
      error: verdict === "remote" ? "remote" : verdict === "unknown-caller" ? "unknown-caller" : verdict === "use-command" ? "use-command"
        : verdict === "service-spawned" ? "service-spawned" : verdict === "foreign-turn" ? "foreign-turn" : "switch-off",
    });
    if (route === "change" || route === "show") opRefusedFromRaw(d, list, route, raw, verdict, ev);
    refuse(res, verdict);
    return true;
  }
  if (raw === null) { send(res, 413, { ok: false, error: "too-large" }); return true; }
  let body: Record<string, unknown> = {};
  if (posted) {
    try { body = JSON.parse(raw); } catch { refuse(res, "bad-value"); return true; }
    if (!body || typeof body !== "object" || Array.isArray(body)) { refuse(res, "bad-value"); return true; }
  }
  const from: HostAppCaller = {
    sid8: facts.sid ? facts.sid.replace(/[^0-9a-zA-Z-]/g, "").slice(0, 8) : "",
    agent: facts.agent ?? "terminal",
    folder: safeFolder(folderRaw),
  };
  // Cel kluczy `session.*`: wyłącznie sesja agenta rozpoznana przez werdykt. Człowiek w Terminalu sesji nie ma.
  const callerSid = facts.agent !== null ? sessionOf(facts.sid) : null;
  // Zgłoszenie i znacznik kroku: wyłącznie sesja agenta na tym Macu (człowiek w Terminalu i proces bez sesji = odmowa).
  if ((route === "report" || route === "mark") && !callerSid) { refuse(res, "no-session"); return true; }
  if (route === "ask") {
    const typed = d.typed;
    return askRoute(req, res, url, askKind!, body, callerSid, {
      bridge: (() => { try { return d.askBridge?.() ?? null; } catch { return null; } })(),
      take: (sid) => typed?.take(sid) ?? null,
      outside: (sid) => { try { return d.turns.isForeign(sid) || d.inputBusy?.(sid) === true; } catch { return true; } },
      log: d.log,
    });
  }
  switch (route) {
    case "state": return stateRoute(res, url, d, list, from, callerSid);
    case "log": return logRoute(res, d, list);
    case "change": return changeRoute(res, body, d, list, facts.agent !== null, from, callerSid, ev);
    case "show": return showRoute(res, body, d, list, from, ev);
    case "report": return serialReport(d, () => reportRoute(res, body, d, from, ev));
    case "mark": return markRoute(res, body, d, ev);
  }
}

/** Kto woła i z jakiej sesji (zdarzenia o przebiegu). */
interface OpEvent { caller: AgentEventCaller; sid: string | null }

/** `agent_op_finished` dla kluczy paczki (albo ekranu `show.<id>`). Tylko wartości z list schematu. */
function opEvent(d: AgentRoutesDeps, ops: string[], result: string, reason: string | null, ev: OpEvent): void {
  if (!d.reports) return;
  try {
    const mode = d.reports.modes.of(ev.sid);
    for (const op of ops.slice(0, 5)) {
      const props = agentOpProps({ op, result, reason, caller: ev.caller, mode });
      if (props) d.reports.flow("agent_op_finished", props);
    }
  } catch { /* zdarzenie jest dodatkiem */ }
}

/** Odmowa werdyktu na `change` albo `show`: klucze z ciała (tylko te z listy), żeby było widać, co agent próbował. */
function opRefusedFromRaw(d: AgentRoutesDeps, list: AgentOpsList, route: "change" | "show", raw: string | null, error: string, ev: OpEvent): void {
  if (!d.reports || !raw) return;
  let ops: string[] = [];
  try {
    const b = JSON.parse(raw) as Record<string, unknown>;
    if (route === "show") ops = typeof b?.screen === "string" && list.screens.some((x) => x.id === b.screen) ? [`show.${b.screen}`] : ["other"];
    else ops = Array.isArray(b?.changes) ? b.changes.map((c: unknown) => {
      const k = (c as { key?: unknown } | null)?.key;
      return typeof k === "string" && findOp(k, list) ? k : "other";
    }) : ["other"];
  } catch { ops = ["other"]; }
  opEvent(d, ops.length ? ops : ["other"], "refused", error, ev);
}

/** Zgłoszenia jedno po drugim (per usługa zgłoszeń): limit sprawdza `prepare`, a zapisuje dopiero `commit` po
 *  odpowiedzi aplikacji, więc równoległe wywołania bez kolejki przeszłyby wszystkie przez ten sam stan limitu. */
const reportQueues = new WeakMap<object, Promise<unknown>>();
function serialReport(d: AgentRoutesDeps, run: () => Promise<true>): Promise<true> {
  const key: object = d.reports ?? d;
  const prev = reportQueues.get(key) ?? Promise.resolve();
  const next = prev.then(run, run);
  reportQueues.set(key, next.catch(() => undefined));
  return next;
}

/** Odmowa przy zamkniętej bramce: wyłączone przez człowieka (`reports-off`), budowa bez wysyłki (`reports-inactive`),
 *  stan jeszcze nie przyszedł albo informacja jeszcze nie stanęła na ekranie (`reports-not-ready`). */
function closedRefusal(e: AgentReportClosed): AgentRefusal {
  return e === "off" ? "reports-off" : e === "pending" ? "reports-not-ready" : "reports-inactive";
}

/** Zgłoszenie agenta: rodzaj i tekst z kontraktu, bramka raportów, limit, zgoda aplikacji (ślad), wysyłka. Odpowiedź
 *  niesie numer, wynik i liczbę zamaskowanych miejsc; tekstu nigdy. */
async function reportRoute(res: ServerResponse, body: Record<string, unknown>, d: AgentRoutesDeps, from: HostAppCaller, ev: OpEvent): Promise<true> {
  const keys = Object.keys(body);
  if (keys.some((k) => k !== "kind" && k !== "text") || typeof body.kind !== "string" || !(REPORT_KINDS as readonly string[]).includes(body.kind)
    || typeof body.text !== "string" || body.text.trim() === "" || [...body.text].length > REPORT_TEXT_MAX || body.text.includes("\u0000")) {
    refuse(res, "bad-value");
    return true;
  }
  // Usługa bez telemetrii (budowa bez trasy zgłoszeń) nic nie wysyła.
  if (!d.reports) { refuse(res, "reports-inactive"); return true; }
  try { await d.reports.refresh?.(); } catch { /* migawka jest dodatkiem */ }
  const ver = d.version();
  const build = Number(ver.build);
  const p = d.reports.prepare({ kind: body.kind, text: body.text, entry: ev.caller === "guide" ? "guide" : "agent",
    app: { app_version: ver.version, ...(Number.isInteger(build) ? { build } : {}) } });
  if (!p.ok) {
    d.log?.("agent.report", { result: p.error === "limit" ? "limit" : p.error === "no-key" ? "no-key" : p.error === "invalid" ? "invalid" : p.error === "off" ? "off" : p.error === "pending" ? "pending" : "inactive" });
    refuse(res, p.error === "limit" ? "report-limit" : p.error === "no-key" ? "no-app" : p.error === "invalid" ? "bad-value" : closedRefusal(p.error));
    return true;
  }
  // Aplikacja sprawdza swoje (przełącznik, raporty, lokalny agent) i zapisuje ślad dla człowieka, zanim cokolwiek wyjdzie.
  const v = await call(res, d, "app.do", { id: randomUUID(), changes: [{ key: REPORT_KEY, value: p.ticket.code }], ask: false, from, origin: "local" as const },
    REPORT_APP_WAIT_MS);
  if (v === null) return true;
  if (v === "error") { refuse(res, "old-app"); return true; }
  if (v === "timeout") { send(res, 200, { result: "failed" }); return true; }
  const r = v as HostCmdValue["app.do"];
  if (r.result !== "applied") {
    // Aplikacja sprzed zgłoszeń agenta odrzuca klucz `about.report` jako `bad-key`.
    if (r.reason === "bad-key") { refuse(res, "old-app"); return true; }
    if (r.reason !== undefined && REASONS.has(r.reason) && REASON_REFUSAL[r.reason]) { refuse(res, REASON_REFUSAL[r.reason]); return true; }
    d.log?.("agent.report", { result: "app-refused" });
    send(res, 200, { result: "failed" });
    return true;
  }
  const c = await d.reports.commit(p.ticket);
  if (!c.ok) {
    d.log?.("agent.report", { result: c.error === "not-saved" ? "not-saved" : c.error === "no-key" ? "no-key" : c.error === "off" ? "off" : c.error === "pending" ? "pending" : "inactive" });
    if (c.error === "not-saved") { send(res, 200, { result: "failed" }); return true; }
    refuse(res, c.error === "no-key" ? "no-app" : closedRefusal(c.error));
    return true;
  }
  d.log?.("agent.report", { result: c.outcome === "sent" ? "sent" : "queued", masked: c.masked });
  send(res, 200, { result: c.outcome, code: REPORT_CODE_PATTERN.test(c.code) ? c.code : "", masked: c.masked });
  return true;
}

/** Znacznik kroku przewodnika: krok z zamkniętej listy, bez tekstu; zdarzenie tylko przy włączonych raportach. */
function markRoute(res: ServerResponse, body: Record<string, unknown>, d: AgentRoutesDeps, ev: OpEvent): true {
  const keys = Object.keys(body);
  if (keys.length !== 1 || typeof body.step !== "string" || !(GUIDE_STEPS as readonly string[]).includes(body.step)) { refuse(res, "bad-value"); return true; }
  const step = body.step as GuideStep;
  try {
    if (d.reports) {
      d.reports.modes.note(ev.sid, step);
      const props = guideStepProps({ step, caller: ev.caller, mode: d.reports.modes.of(ev.sid) });
      if (props) d.reports.flow("guide_step_marked", props);
    }
  } catch { /* zdarzenie jest dodatkiem */ }
  d.log?.("agent.mark", { step });
  send(res, 200, { result: "marked" });
  return true;
}

/** Sesja w ramce `session.*`: ten sam wzór co klucz `agent:<sesja>` usługi; inna postać = brak sesji. */
const SESSION_SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;
function sessionOf(sid: string | null | undefined): string | null {
  return typeof sid === "string" && SESSION_SID_RE.test(sid) ? sid : null;
}

/** Ramka z kluczem `session.*`: wołający z pełną sesją z werdyktu. */
function withSession(from: HostAppCaller, callerSid: string): HostAppCaller {
  return { ...from, sid: callerSid };
}

/** Najwięcej znaków nazwy folderu w ramce (aplikacja pokazuje ją przy wcięciu). */
export const FOLDER_MAX = 24;

/** Nazwa folderu do ramki `app.do` / `app.show`: bez znaków sterujących, znaków kierunku pisma, separatorów linii
 *  i akapitu oraz znaków niewidocznych (spacja zerowej szerokości, łączniki, BOM), przycięta do `FOLDER_MAX` znaków
 *  (całych, bez rozcinania par zastępczych). */
export function safeFolder(name: unknown): string {
  if (typeof name !== "string") return "";
  const clean = name.replace(/[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069\ufeff]/g, "").trim();
  return Array.from(clean).slice(0, FOLDER_MAX).join("").trim();
}

/** Host i odpowiedź: null = odmowa już wysłana. */
async function call<K extends "app.read" | "app.do" | "app.show" | "app.log">(res: ServerResponse, d: AgentRoutesDeps, op: K,
  args: Parameters<AppHost["app"]>[1] & object, waitMs?: number): Promise<HostCmdValue[K] | "timeout" | "error" | null> {
  const host = d.app();
  if (!host) { refuse(res, "no-app"); return null; }
  let r: AppReply<K>;
  try { r = await host.app(op, args as never, waitMs) as AppReply<K>; } catch { r = { ok: false, why: "error" }; }
  if (r.ok) return r.value;
  if (r.why === "unsupported") { refuse(res, "old-app"); return null; }
  if (r.why === "gone") { refuse(res, "no-app"); return null; }
  return r.why;
}

async function stateRoute(res: ServerResponse, url: URL, d: AgentRoutesDeps, list: AgentOpsList, from: HostAppCaller,
  callerSid: string | null): Promise<true> {
  const keysRaw = url.searchParams.get("keys");
  const explicit = keysRaw !== null && keysRaw.trim() !== "";
  let keys: string[];
  if (explicit) {
    keys = [...new Set(keysRaw!.split(",").map((k) => k.trim()).filter(Boolean))];
    if (keys.length > 200 || keys.some((k) => { const o = findOp(k, list); return !o || o.kind === "do"; })) { refuse(res, "bad-key"); return true; }
  } else {
    // Bez jawnych kluczy: wszystko oprócz wartości `personal` (te wychodzą tylko przez `get KEY`) i kluczy sesji
    // wołającego (te tylko jawnie, z sesją).
    keys = list.operations.filter((o) => o.kind !== "do" && o.value !== "personal" && !isSessionKey(o.key)).map((o) => o.key);
  }
  // Klucze `session.*` w osobnym odczycie z sesją wołającego; bez sesji odpadają (sam taki klucz = `no-session`).
  const sessionKeys = keys.filter(isSessionKey);
  const plainKeys = keys.filter((k) => !isSessionKey(k));
  if (sessionKeys.length && !plainKeys.length && !callerSid) { refuse(res, "no-session"); return true; }
  // Klucze nowsze niż pierwsza aplikacja z `app.*`: osobna ramka, żeby aplikacja sprzed nich czytała resztę.
  const lateKeys = plainKeys.filter(isLateKey);
  const baseKeys = plainKeys.filter((k) => !isLateKey(k));
  const got: Record<string, unknown> = {};
  let lateRead = false;
  if (baseKeys.length) {
    const v = await call(res, d, "app.read", { keys: baseKeys });
    if (v === null) return true;
    // Aplikacja nie odpowiedziała: nie udajemy pustego stanu.
    if (v === "timeout" || v === "error") { refuse(res, "no-app"); return true; }
    Object.assign(got, pick((v as HostCmdValue["app.read"]).values, baseKeys));
  }
  let tailscaleMs: number | null = null;
  if (lateKeys.length) {
    const started = Date.now();
    const v = await call(res, d, "app.read", { keys: lateKeys });
    if (lateKeys.includes(TAILSCALE_KEY)) tailscaleMs = Date.now() - started;
    if (v === null) return true;
    if (v === "timeout" || v === "error") {
      // Aplikacja bez tych kluczy odrzuca ramkę: reszta odpowiedzi zostaje, sam taki odczyt = `old-app`.
      if (!baseKeys.length && !(sessionKeys.length && callerSid)) { refuse(res, v === "error" ? "old-app" : "no-app"); return true; }
    } else { Object.assign(got, pick((v as HostCmdValue["app.read"]).values, lateKeys)); lateRead = true; }
  }
  if (sessionKeys.length && callerSid) {
    const v = await call(res, d, "app.read", { keys: sessionKeys, from: withSession(from, callerSid) });
    if (v === null) return true;
    if (v === "timeout" || v === "error") {
      // Aplikacja bez kluczy `session.*` odrzuca taki odczyt: reszta odpowiedzi zostaje, sam odczyt sesji = `old-app`.
      if (!baseKeys.length && !lateRead) { refuse(res, v === "error" ? "old-app" : "no-app"); return true; }
    } else Object.assign(got, pick((v as HostCmdValue["app.read"]).values, sessionKeys));
  }
  const values: Record<string, string> = {};
  for (const k of keys) {
    const op = findOp(k, list)!;
    const s = safeValue(op, got[k], explicit);
    if (s !== null) values[k] = s;
  }
  const ver = d.version();
  let on = false;
  try { on = d.switchOn() === true; } catch { on = false; }
  const checked = values[TAILSCALE_KEY] !== undefined && tailscaleMs !== null ? { [TAILSCALE_KEY]: tailscaleChecked(d, tailscaleMs) } : null;
  send(res, 200, { schema: 1, version: ver.version, build: ver.build, switch: on, values, problems: stateProblems(values, on), ...(checked ? { checked } : {}) });
  return true;
}

const TAILSCALE_KEY = "multiplayer.tailscale";
/** Ostatnie `show tailscale` z wynikiem `shown` (czas `d.now`). */
const tailscaleShownAt = new WeakMap<AgentRoutesDeps, number>();

/** Kiedy aplikacja sprawdziła Tailscale (`TAILSCALE_CHECKED`). Odczyt, który trwał do limitu aplikacji, oddał stan
 *  z pamięci sprzed nowego sprawdzenia; szybki odczyt w `TAILSCALE_APP_FRESH_MS` po `show tailscale` mógł oddać stan
 *  z pamięci sprzed okna (aplikacja nie unieważnia pamięci przy tym ekranie). */
function tailscaleChecked(d: AgentRoutesDeps, ms: number): TailscaleChecked {
  if (ms >= (d.tailscaleWaitMs ?? TAILSCALE_APP_WAIT_MS)) return "earlier";
  const shown = tailscaleShownAt.get(d);
  if (shown !== undefined && (d.now ?? Date.now)() - shown < TAILSCALE_APP_FRESH_MS) return "earlier";
  return "now";
}

/** Wartości odczytu tylko dla kluczy tej ramki (aplikacja nie dopisze klucza spoza prośby). */
function pick(values: unknown, keys: string[]): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  if (!values || typeof values !== "object") return out;
  for (const k of keys) if (Object.prototype.hasOwnProperty.call(values, k)) out[k] = (values as Record<string, unknown>)[k];
  return out;
}

async function logRoute(res: ServerResponse, d: AgentRoutesDeps, list: AgentOpsList): Promise<true> {
  const v = await call(res, d, "app.log", {});
  if (v === null) return true;
  if (v === "timeout" || v === "error") { refuse(res, "no-app"); return true; }
  const entries: AgentLogEntry[] = [];
  {
    for (const e of (v as HostCmdValue["app.log"]).entries.slice(-LOG_MAX)) {
      const op = typeof e.key === "string" ? findOp(e.key, list) : undefined;
      if (!op || typeof e.at !== "string" || !/^[0-9T:.+\-Z]{10,40}$/.test(e.at) || !AGENTS.has(e.agent) || !CHANGE_RESULTS.has(e.result)) continue;
      // Dziennik nigdy nie niesie wartości `personal` ani `secret`. Zgłoszenie agenta niesie sam numer.
      const value = op.key === REPORT_KEY ? (typeof e.value === "string" && REPORT_CODE_PATTERN.test(e.value) ? e.value : "")
        : op.kind === "do" ? "" : safeValue(op, e.value, false) ?? "";
      const cause = e.result === "failed" ? knownCause(e.cause) : undefined;
      entries.push({ at: e.at, agent: e.agent as AgentLogEntry["agent"], key: op.key, value, result: e.result as AgentChangeResult, ...(cause ? { cause } : {}) });
    }
  }
  send(res, 200, { entries });
  return true;
}

/** Wartości pary `do ACTION`: `run` wysyła polecenie (`DO_VALUE` w agent-cli/main.ts), `""` zostaje dla zgodności. */
export const DO_VALUES: ReadonlySet<string> = new Set(["run", ""]);

/** `do ACTION` jedzie tą samą trasą: jedna para `{key: ACTION, value: "run"}` (albo `""`). Do aplikacji idzie `""`. */
function parseDo(changes: unknown, list: AgentOpsList): { ok: true; changes: AgentChangePair[]; ask: boolean } | { ok: false; error: AgentRefusal } | null {
  if (!Array.isArray(changes) || changes.length !== 1) return null;
  const c = changes[0] as AgentChangePair | null;
  const op = typeof c?.key === "string" ? findOp(c.key, list) : undefined;
  if (!op || op.kind !== "do") return null;
  if (typeof c!.value !== "string" || !DO_VALUES.has(c!.value)) return { ok: false, error: "bad-value" };
  return { ok: true, changes: [{ key: op.key, value: "" }], ask: needsAsk(op, "") };
}

async function changeRoute(res: ServerResponse, body: Record<string, unknown>, d: AgentRoutesDeps, list: AgentOpsList, agent: boolean,
  from: HostAppCaller, callerSid: string | null, ev: OpEvent): Promise<true> {
  const parsed = parseDo(body.changes, list) ?? parseAgentChange(body.changes, { agent }, list);
  const bodyKeys = (): string[] => (Array.isArray(body.changes) ? body.changes : []).map((c: unknown) => {
    const k = (c as { key?: unknown } | null)?.key;
    return typeof k === "string" && findOp(k, list) ? k : "other";
  });
  if (!parsed.ok) { opEvent(d, bodyKeys().length ? bodyKeys() : ["other"], "refused", parsed.error, ev); refuse(res, parsed.error); return true; }
  const keysOf = parsed.changes.map((c) => c.key);
  // `session.*` działa tylko na sesji wołającego: cel z werdyktu; ciało żądania celu nie ma i nie może go podać.
  const forSession = parsed.changes.some((c) => isSessionKey(c.key));
  if (forSession && !callerSid) { opEvent(d, keysOf, "refused", "no-session", ev); refuse(res, "no-session"); return true; }
  const caller = forSession && callerSid ? withSession(from, callerSid) : from;
  const id = randomUUID();
  const v = await call(res, d, "app.do", { id, changes: parsed.changes, ask: parsed.ask, from: caller, origin: "local" as const },
    d.doWaitMs ?? HOST_RPC_TIMEOUT_MS["app.do"]);
  if (v === null) return true;
  // Aplikacja sprzed `session.*` (albo sprzed nowszych kluczy) odrzuca ramkę z nieznanym kluczem jako błąd argumentów:
  // nic się nie zmieniło.
  if (v === "error" && (forSession || parsed.changes.some((c) => isLateKey(c.key)))) { refuse(res, "old-app"); return true; }
  if (v === "timeout" || v === "error") {
    const result: AgentChangeResult = v === "timeout" ? "timeout" : "failed";
    opEvent(d, keysOf, result, v, ev);
    send(res, 200, { id, result, results: parsed.changes.map((c) => ({ key: c.key, result })), ...(result === "failed" ? { cause: "apply-error" } : {}) });
    return true;
  }
  const r = v as HostCmdValue["app.do"];
  if (r.reason !== undefined && REASONS.has(r.reason) && REASON_REFUSAL[r.reason]) {
    opEvent(d, keysOf, "refused", r.reason, ev);
    refuse(res, REASON_REFUSAL[r.reason]);
    return true;
  }
  let result: AgentChangeResult = CHANGE_RESULTS.has(r.result) ? r.result as AgentChangeResult : "failed";
  if (r.reason !== undefined && !REASONS.has(r.reason)) result = "failed";
  const asked = new Set(parsed.changes.map((c) => c.key));
  const byKey = new Map(r.results.filter((x) => asked.has(x.key)).map((x) => [x.key, x]));
  const results = parsed.changes.map((c) => {
    const x = byKey.get(c.key);
    // `applied` tylko wtedy, gdy aplikacja potwierdziła całą paczkę; pojedynczy wynik nie może być lepszy niż całość.
    const one: AgentChangeResult = result !== "applied" ? result : x && x.result === "applied" ? "applied" : "failed";
    const undo = one === "applied" && x ? safeUndo(x.undo, c.key, list) : undefined;
    return { key: c.key, result: one, ...(undo ? { undo } : {}) };
  });
  if (result === "applied" && results.some((x) => x.result !== "applied")) result = "failed";
  // `failed` bez przyczyny z listy (aplikacja sprzed przyczyn albo odpowiedź spoza kontraktu) = `apply-error`.
  const cause = result !== "failed" ? undefined : knownCause(r.cause) ?? "apply-error";
  // Wynik jako literał (lista linii z generatora): w zgłoszeniu jest widoczny, a nie `<hidden>`.
  d.log?.("agent.change", { result: result === "applied" ? "applied" : result === "declined" ? "declined" : result === "timeout" ? "timeout"
    : result === "busy" ? "busy" : result === "no-notch" ? "no-notch" : "failed", n: results.length, ...(cause ? { cause } : {}) });
  opEvent(d, keysOf, result, r.reason !== undefined && REASONS.has(r.reason) ? r.reason : null, ev);
  send(res, 200, { id, result, results, ...(cause ? { cause } : {}) });
  return true;
}

/** Okno limitu `show` (wszyscy wołający). */
const showTimes = new WeakMap<AgentRoutesDeps, number[]>();

async function showRoute(res: ServerResponse, body: Record<string, unknown>, d: AgentRoutesDeps, list: AgentOpsList, from: HostAppCaller,
  ev: OpEvent): Promise<true> {
  const screen = body.screen;
  if (typeof screen !== "string" || !list.screens.some((s) => s.id === screen)) { opEvent(d, ["other"], "refused", "bad-value", ev); refuse(res, "bad-value"); return true; }
  const op = `show.${screen}`;
  const now = (d.now ?? Date.now)();
  const times = (showTimes.get(d) ?? []).filter((t) => now - t < 60_000);
  if (times.length >= AGENT_SHOW_PER_MIN) { showTimes.set(d, times); refuse(res, "cooling-down", { limit: "per-minute" }); return true; }
  times.push(now);
  showTimes.set(d, times);
  const v = await call(res, d, "app.show", { screen, from });
  if (v === null) return true;
  // Aplikacja sprzed nowszych ekranów odrzuca ramkę z nieznanym ekranem: to wersja aplikacji, nie błąd.
  if (v === "error" && LATE_SCREENS.has(screen)) { refuse(res, "old-app"); return true; }
  if (v === "timeout" || v === "error") { send(res, 200, { result: "failed" }); return true; }
  const r = v as HostCmdValue["app.show"];
  if (r.reason !== undefined && REASONS.has(r.reason) && REASON_REFUSAL[r.reason]) {
    opEvent(d, [op], "refused", r.reason, ev);
    refuse(res, REASON_REFUSAL[r.reason]);
    return true;
  }
  const result = SHOW_RESULTS.has(r.result) && (r.reason === undefined || REASONS.has(r.reason)) ? r.result : "failed";
  if (screen === "tailscale" && result === "shown") tailscaleShownAt.set(d, now);
  opEvent(d, [op], result, r.reason !== undefined && REASONS.has(r.reason) ? r.reason : null, ev);
  send(res, 200, { result });
  return true;
}
