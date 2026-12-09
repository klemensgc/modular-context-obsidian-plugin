/** Powiadomienia tablicy (krok 12): baner macOS, gdy agent czeka na człowieka albo skończył
 *  długą turę, a właściciel nie patrzy ani na tablicę, ani na terminal tej sesji.
 *
 *  Wyzwalacze (z przejść SessionRec, porównanie poprzedni → następny rekord):
 *    - wejście w waiting|blocked (dedup po sid+requestId; bez decyzji mostka każde wejście
 *      z fazy innej niż oczekiwanie jest nowym dialogiem — klucz ze znacznika przejścia), o ile
 *      tura trwa już co najmniej próg uwagi (UX1 P4, `core/attention.ts`, domyślnie 60 s; nieznany
 *      początek tury = baner jak dawniej),
 *    - Stop po turze co najmniej progu uwagi (UX1 P4: ten sam próg co dźwięk i widget; wcześniej
 *      2 min; początek tury: prompt, ostatni Stop albo zaobserwowane
 *      wyjście z idle — wybudzenie bez promptu nie dziedziczy startu starej tury),
 *    - StopFailure (hookError; także ta sama klasa błędu w kolejnej turze).
 *  Tylko zdarzenia z hooków: sesje odtworzone z dysku, uzgadnianie CLI/procesów i rollout Codexa
 *  niczego nie wyzwalają. Wyciszenie: tablica otwarta albo terminal sesji na pierwszym planie,
 *  gdy właściciel był aktywny w ostatniej minucie. Limity: 1 baner na sesję na 30 s (baner
 *  zatrzymany limitem sesji jest odraczany do końca okna, o ile sytuacja trwa), 20 na godzinę.
 *
 *  Poufność: treść banera to wyłącznie nazwa katalogu, rodzaj zdarzenia, nazwa narzędzia (biała
 *  lista znaków) i klasa błędu — nigdy prompt, pytanie, tool_input ani początek odpowiedzi.
 *  Tekst idzie do osascript wyłącznie przez argv (`on run argv`), nigdy sklejony w skrypt.
 *  Baner rutyny (`kind: "routine"`, spec D2 v2 §7.3, K0-27; `routineNotice`, budzik `RoutineService`):
 *  tytuł „moduleONE”, podtytuł = etykieta projektu (nazwa katalogu), treść = rodzaj zdarzenia
 *  („Pora na rutynę”) — nigdy tytuł rutyny, szablon ani wartości placeholderów. Nie dotyczy sesji
 *  (`sid` pusty), więc nie przechodzi przez limity per sesja ani odroczenia `NoticeController`.
 *  Telegram: następna runda (kanał zewnętrzny) — tu tylko zaślepka bez sieci. */
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { basename } from "node:path";
import { promisify } from "node:util";
import type { AgentEvent, AgentKind, SessionRec, State } from "./state";
import { errorClass, type LogFields } from "./logger";
import { ATTENTION_MIN_TURN_MS, attentionWorthy, type InterruptSource } from "./core/attention";

/** `routine` = przypomnienie rutyny (spec D2 v2 §7.3) — buduje je wyłącznie `routineNotice`. */
export type NoticeKind = "ask" | "plan" | "permission" | "input" | "done" | "error" | "routine";

export interface DockNotice {
  /** Klucz deduplikacji (sid + rodzaj + identyfikator zdarzenia). */
  key: string;
  sid: string;
  agent: AgentKind;
  kind: NoticeKind;
  title: string;
  subtitle: string;
  message: string;
}

export interface Notifier {
  notify(n: DockNotice): Promise<void>;
}

export const NOTICE_LIMITS = {
  /** Najwyżej jeden baner na sesję w tym oknie. */
  perSessionMs: 30_000,
  /** Najwyżej tyle banerów w przesuwnym oknie godziny. */
  perHour: 20,
  /** Domyślny próg uwagi (UX1 P4): Stop i wejście w oczekiwanie wyzwalają baner tylko po turze ≥ tyle.
   *  Żywa wartość = ustawienie `attentionMinTurnMs` (NoticeController.minTurnMs). */
  longTurnMs: ATTENTION_MIN_TURN_MS,
  /** Właściciel aktywny krócej niż tyle temu = patrzy (tablica/terminal wyciszają). */
  quietIdleMs: 60_000,
  /** Pojemność FIFO kluczy już obsłużonych. */
  seenMax: 512,
};
const HOUR_MS = 3_600_000;

export interface NoticeContext {
  /** Ustawienie dockNotify. */
  enabled: boolean;
  /** Ktoś trzyma tablicę otwartą (lease widza). */
  viewerActive: boolean;
  /** HIDIdleTime właściciela; null = nieznane (nie wycisza). */
  ownerIdleMs: number | null;
  /** Terminal sesji jest na pierwszym planie (fakt hosta `focused`). */
  terminalFocused: boolean;
}

export interface NoticeLimits {
  seen: string[];
  lastAt: Record<string, number>;
  recent: number[];
}

export function emptyNoticeLimits(): NoticeLimits {
  return { seen: [], lastAt: {}, recent: [] };
}

export type NoticeReason =
  | "none" | "not-hook" | "dup" | "disabled" | "viewer" | "focused" | "rate-session" | "rate-global" | "sent"
  /** Runda 2 widgetu (D6), od WP-FOLLOW-CUSTOMIZE: sesja nieśledzona nie przerywa banerem (także z workflowem). */
  | "no-bell";

/** Zdarzenia, które nie są świeżym hookiem tej sesji (uzgadnianie, odtworzenie z dysku). */
const NOT_HOOK_EVENTS: ReadonlySet<string> = new Set(["cli.sync", "proc.sync", "restore", "rollout.touch", "codex.metadata", "codex.rollout"]);
const TOOL_RE = /^[A-Za-z0-9_.:-]{1,40}$/;
const ERROR_RE = /^[A-Za-z0-9_.:-]{1,48}$/;

const isWaiting = (r: SessionRec | undefined) => !!r && (r.phase === "waiting" || r.phase === "blocked");
const isIdle = (r: SessionRec | undefined) => !r || r.phase === "idle" || r.phase === "ended";
/** Narzędzia-dialogi: przy zamkniętej tablicy PreToolUse daje tool.pre (detail = nazwa), a dialog
 *  widać dopiero z Notification — rodzaj banera bierzemy wtedy z poprzedniego rekordu. */
const DIALOG_TOOLS: Record<string, NoticeKind> = { AskUserQuestion: "ask", ExitPlanMode: "plan" };

function waitKind(prev: SessionRec | undefined, rec: SessionRec): NoticeKind {
  const tool = rec.waitTool?.toolName ?? null;
  if (tool && DIALOG_TOOLS[tool]) return DIALOG_TOOLS[tool];
  if (rec.waitTool) return "permission";
  if (prev && prev.phase === "working" && DIALOG_TOOLS[prev.detail]) return DIALOG_TOOLS[prev.detail];
  // Notification permission_prompt bez PermissionRequest: dialog zgody bez nazwy narzędzia.
  return rec.detail === "dialog w terminalu" ? "permission" : "input";
}

export interface NoticeTrigger {
  key: string;
  kind: NoticeKind;
  tool: string | null;
  /** Początek tury użyty przy „skończył" (null dla pozostałych rodzajów). */
  turnStart: number | null;
}

/** Początek tury przy Stopie: najpóźniejszy z (prompt, poprzedni Stop, zaobserwowane wyjście z idle).
 *  null = nieznany (demon wystartował w trakcie tury i nie widział promptu) — wtedy bez banera. */
export function turnStartOf(prev: SessionRec | undefined, next: SessionRec, observed: number | null = null): number | null {
  if (next.turnStartedAt === null && observed === null) return null;
  return Math.max(next.turnStartedAt ?? -Infinity, prev?.lastStop?.at ?? -Infinity, observed ?? -Infinity);
}

/** Wyzwalacz z przejścia rekordu; null = nic do powiadomienia. Czysta funkcja.
 *  eventKind: rodzaj zdarzenia, które dało `next` (powtórzony StopFailure tej samej klasy);
 *  observedTurnStart: wyjście z idle zaobserwowane przez kontroler (NoticeController);
 *  minTurnMs: próg uwagi (UX1 P4) — krótka tura nie daje banera „czeka” ani „skończył”. */
export function noticeTrigger(prev: SessionRec | undefined, next: SessionRec,
  eventKind: AgentEvent["kind"] | null = null, observedTurnStart: number | null = null,
  minTurnMs: number = NOTICE_LIMITS.longTurnMs): NoticeTrigger | null {
  if (prev === next) return null;
  const sid = next.sid;
  if (isWaiting(next)) {
    // Krótka tura (np. pytanie zaraz po prompcie): bez banera. Nieznany początek tury — jak dawniej.
    const start = turnStartOf(prev, next, observedTurnStart);
    if (start !== null && !attentionWorthy(next.lastEventAt - start, minTurnMs)) return null;
    const tool = next.waitTool?.toolName ?? null;
    const before = new Set(prev?.pending ?? []);
    const fresh = next.pending.find((id) => !before.has(id));
    if (fresh) return { key: `${sid}|r|${fresh}`, kind: waitKind(prev, next), tool, turnStart: null };
    // blocked → waiting (passthrough tej samej decyzji) albo dalsze czekanie: bez nowego banera.
    if (isWaiting(prev)) return null;
    // Wejście w oczekiwanie z innej fazy = nowy dialog (PermissionRequest nie niesie tool_use_id,
    // więc druga zgoda na to samo narzędzie w tej samej turze musi mieć własny klucz). Klucz bez
    // żadnego tekstu z sesji: znacznik czasu zdarzenia wejścia + rewizja rekordu.
    return { key: `${sid}|w|${next.lastEventAt}|${next.rev}`, kind: waitKind(prev, next), tool, turnStart: null };
  }
  if (next.hookError && (next.hookError !== (prev?.hookError ?? null)
    || (eventKind === "stop.failure" && !!prev && prev.phase !== "idle"))) {
    return { key: `${sid}|e|${next.lastEventAt}|${next.rev}`, kind: "error", tool: null, turnStart: null };
  }
  const stop = next.lastStop;
  if (next.phase === "idle" && stop && stop.at !== (prev?.lastStop?.at ?? null) && !next.hookError) {
    const turnStart = turnStartOf(prev, next, observedTurnStart);
    if (turnStart !== null && attentionWorthy(stop.at - turnStart, minTurnMs)) {
      return { key: `${sid}|s|${stop.at}`, kind: "done", tool: null, turnStart };
    }
  }
  return null;
}

/** Jedna linia bez znaków sterujących. */
function clean(s: string, max: number): string {
  // eslint-disable-next-line no-control-regex
  const t = s.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, " ").replace(/\s+/g, " ").trim();
  return t.length > max ? t.slice(0, max - 1) + "…" : t;
}

const agentLabel = (agent: AgentKind) => (agent === "codex" ? "Codex" : "Claude Code");

/** Treść banera: wyłącznie metadane (bez promptów, pytań, tool_input, początku odpowiedzi). */
export function noticeContent(rec: SessionRec, kind: NoticeKind, tool: string | null,
  turnStart: number | null = rec.turnStartedAt): Pick<DockNotice, "title" | "subtitle" | "message"> {
  const label = agentLabel(rec.agent);
  // Nie rec.title: tytuł z `claude agents` bywa generowany z treści promptu.
  const dir = rec.cwd ? clean(basename(rec.cwd), 64) : "";
  const safeTool = tool && TOOL_RE.test(tool) ? tool : null;
  let subtitle: string;
  switch (kind) {
    case "ask": subtitle = "pyta"; break;
    case "plan": subtitle = "plan do akceptacji"; break;
    case "permission": subtitle = safeTool ? `zgoda na narzędzie ${safeTool}` : "zgoda na narzędzie"; break;
    case "input": subtitle = "czeka na odpowiedź"; break;
    case "done": subtitle = "skończył"; break;
    case "error": subtitle = `błąd: ${rec.hookError && ERROR_RE.test(rec.hookError) ? rec.hookError : "nieznany"}`; break;
    // Rekord sesji nie daje banera rutyny (`noticeTrigger` go nie wyzwala); gałąź tylko dla kompletności.
    case "routine": subtitle = ROUTINE_MESSAGE.pl; break;
  }
  let message = label;
  if (kind === "done" && rec.lastStop && turnStart !== null) {
    message += ` · tura ${Math.max(1, Math.round((rec.lastStop.at - turnStart) / 60_000))} min`;
  }
  return { title: clean(dir || label, 64), subtitle: clean(subtitle, 80), message: clean(message, 80) };
}

export interface DecideNoticeInput {
  prev?: SessionRec;
  next: SessionRec;
  /** Rodzaj zdarzenia, które dało ten stan; null = wczytanie migawki. */
  eventKind: AgentEvent["kind"] | null;
  /** sid zdarzenia (gdy je niesie) — inna sesja niż rekord = to nie jej hook. */
  eventSid?: string | null;
  /** Wyjście z idle zaobserwowane przez kontroler (początek tury bez promptu). */
  observedTurnStart?: number | null;
  /** Próg uwagi (UX1 P4); brak = `NOTICE_LIMITS.longTurnMs`. */
  minTurnMs?: number;
  now: number;
  ctx: NoticeContext;
  limits: NoticeLimits;
}

export interface DecideNoticeResult {
  notice: DockNotice | null;
  reason: NoticeReason;
  limits: NoticeLimits;
  /** Przy reason "rate-session": wyzwalacz do odroczenia i najwcześniejsza chwila ponownej próby. */
  deferred?: { trigger: NoticeTrigger; at: number };
}

/** Polityka powiadomień (czysta): wyzwalacz → bramki → baner albo powód pominięcia. */
export function decideNotice(i: DecideNoticeInput): DecideNoticeResult {
  const { next, limits } = i;
  const trigger = noticeTrigger(i.prev, next, i.eventKind, i.observedTurnStart ?? null, i.minTurnMs ?? NOTICE_LIMITS.longTurnMs);
  if (!trigger) return { notice: null, reason: "none", limits };
  if (next.phaseSrc !== "hook" || i.eventKind === null || NOT_HOOK_EVENTS.has(i.eventKind)
    || (i.eventSid != null && i.eventSid !== next.sid)) {
    return { notice: null, reason: "not-hook", limits };
  }
  return gateNotice(trigger, next, i.now, i.ctx, limits);
}

/** Bramki wspólne dla świeżego wyzwalacza i odroczonego banera: dedup, ustawienie, wyciszenia,
 *  limity. Klucz jest oznaczany jako obsłużony przy wysłaniu i przy wyciszeniu (widz, fokus,
 *  wyłączone, limit godzinny) — ale NIE przy limicie sesji: wtedy baner jest odraczany. */
export function gateNotice(trigger: NoticeTrigger, next: SessionRec, now: number, ctx: NoticeContext, limits: NoticeLimits): DecideNoticeResult {
  if (limits.seen.includes(trigger.key)) return { notice: null, reason: "dup", limits };
  const seen = [...limits.seen, trigger.key].slice(-NOTICE_LIMITS.seenMax);
  const marked: NoticeLimits = { ...limits, seen };
  if (!ctx.enabled) return { notice: null, reason: "disabled", limits: marked };
  const present = ctx.ownerIdleMs !== null && ctx.ownerIdleMs < NOTICE_LIMITS.quietIdleMs;
  if (ctx.viewerActive && present) return { notice: null, reason: "viewer", limits: marked };
  if (ctx.terminalFocused && present) return { notice: null, reason: "focused", limits: marked };
  const last = limits.lastAt[next.sid];
  if (last !== undefined && now - last < NOTICE_LIMITS.perSessionMs) {
    return { notice: null, reason: "rate-session", limits, deferred: { trigger, at: last + NOTICE_LIMITS.perSessionMs } };
  }
  const recent = limits.recent.filter((t) => now - t < HOUR_MS);
  if (recent.length >= NOTICE_LIMITS.perHour) return { notice: null, reason: "rate-global", limits: { ...marked, recent } };
  const lastAt: Record<string, number> = {};
  for (const [sid, at] of Object.entries(limits.lastAt)) if (now - at < NOTICE_LIMITS.perSessionMs) lastAt[sid] = at;
  lastAt[next.sid] = now;
  const notice: DockNotice = {
    key: trigger.key, sid: next.sid, agent: next.agent, kind: trigger.kind,
    ...noticeContent(next, trigger.kind, trigger.tool, trigger.turnStart),
  };
  return { notice, reason: "sent", limits: { seen, lastAt, recent: [...recent, now] } };
}

/** Czy odroczony baner nadal opisuje bieżącą sytuację sesji (inaczej przepada bez wysyłki). */
export function deferredStillValid(trigger: NoticeTrigger, rec: SessionRec | undefined): boolean {
  if (!rec || rec.phaseSrc !== "hook") return false;
  switch (trigger.kind) {
    case "ask": case "plan": case "permission": case "input": return isWaiting(rec);
    // Tura, którą Claude Code sam zaczyna po końcu polecenia w tle (`<task-notification>`), nie unieważnia banera
    // „skończył” poprzedniego Stopu: licznik poleceń w tle z tamtego Stopu trwa do Stopu tej tury. Sesja, która w tej
    // turze czeka na zgodę albo odpowiedź, nie dostaje spóźnionego „skończył”.
    case "done": return rec.phase === "idle" || (rec.phase === "working" && (rec.background ?? 0) > 0);
    case "error": return rec.phase === "idle";
    case "routine": return false;
  }
}

/** Treść banera rutyny wg `language` profilu (spec D2 v2 §7.3: „Pora na rutynę” / „A routine is due”). */
export const ROUTINE_MESSAGE = Object.freeze({ pl: "Pora na rutynę", en: "A routine is due" });

export interface RoutineNoticeInput {
  /** `rt_` + 12 hex (tylko do klucza deduplikacji, nie do treści). */
  routineId: string;
  /** Data lokalna slotu `YYYY-MM-DD`. */
  slot: string;
  /** Etykieta projektu (ostatni segment korzenia; dozwolona przez politykę jako nazwa katalogu). */
  projectLabel: string;
  language: "pl" | "en" | string;
}

/** Baner rutyny (K0-27, polityka `notify.ts:15-17`): bez tytułu rutyny i szablonu w żadnym polu.
 *  `key` = `rt:<id>:<slot>`, `sid` pusty (to nie sesja), `agent` = `claude` (rutynę uruchamia Claude Code). */
export function routineNotice(i: RoutineNoticeInput): DockNotice {
  const label = clean(typeof i.projectLabel === "string" ? i.projectLabel : "", 64);
  return {
    key: `rt:${i.routineId}:${i.slot}`, sid: "", agent: "claude", kind: "routine",
    title: "moduleONE",
    subtitle: label || "moduleONE",
    message: i.language === "en" ? ROUTINE_MESSAGE.en : ROUTINE_MESSAGE.pl,
  };
}

/** argv osascript: tekst wyłącznie jako argumenty skryptu `on run argv` (po `--`). */
export function bannerArgv(n: DockNotice): string[] {
  return [
    "-e", "on run argv",
    "-e", "display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv)",
    "-e", "end run",
    "--", n.message, n.title, n.subtitle,
  ];
}

type Run = (file: string, args: string[], opts: { timeout: number }) => Promise<unknown>;
type Log = (event: string, fields?: LogFields) => void;

/** Baner Centrum powiadomień przez /usr/bin/osascript (bez Automation/TCC). Poza macOS: no-op. */
export class MacBannerNotifier implements Notifier {
  private readonly run: Run;
  private readonly log: Log;
  private readonly platform: string;

  constructor(deps: { run?: Run; log?: Log; platform?: string } = {}) {
    this.run = deps.run ?? (promisify(execFile) as unknown as Run);
    this.log = deps.log ?? (() => undefined);
    this.platform = deps.platform ?? process.platform;
  }

  async notify(n: DockNotice): Promise<void> {
    if (this.platform !== "darwin") return;
    try {
      await this.run("/usr/bin/osascript", bannerArgv(n), { timeout: 3000 });
      this.log("notify.sent", { kind: n.kind });
    } catch (e) {
      // Tylko klasa błędu — stderr osascript mógłby zawierać tekst banera.
      this.log("notify.error", { code: errorClass(e) });
    }
  }
}

/** Zaślepka kanału Telegram (następna runda): zero sieci, zero efektów. */
export class TelegramNotifier implements Notifier {
  async notify(_n: DockNotice): Promise<void> {}
}

type Schedule = (fn: () => void, ms: number) => () => void;

const defaultSchedule: Schedule = (fn, ms) => {
  const timer = setTimeout(fn, ms);
  timer.unref?.();
  return () => clearTimeout(timer);
};

/** Klej (nieczysty): poprzedni stan, limity i kontekst chwili → polityka → notifier. Pamięta też
 *  zaobserwowane początki tur (wyjście z idle) i odroczone banery (limit sesji). */
export class NoticeController {
  private prev: State;
  private limits: NoticeLimits = emptyNoticeLimits();
  private readonly notifier: Notifier;
  private readonly ctx: (rec: SessionRec) => NoticeContext;
  private readonly now: () => number;
  private readonly log: Log;
  private readonly schedule: Schedule;
  private readonly minTurnMs: () => number;
  /** Runda 2 (D6): dzwonek i workflow sesji; brak = reguła sprzed rundy 2 (każda sesja po turze ≥ próg). */
  private readonly interrupt: ((sid: string, turnStartedAt: number | null) => InterruptSource | null) | null;
  /** sid → chwila zaobserwowanego wyjścia z idle (początek tury także bez promptu). */
  private readonly turnStart = new Map<string, number>();
  /** sid → odroczony baner (najwyżej jeden na sesję; nowszy wypiera starszy). */
  private readonly deferred = new Map<string, { trigger: NoticeTrigger; cancel: () => void }>();

  constructor(o: { initial: State; notifier: Notifier; ctx: (rec: SessionRec) => NoticeContext; now?: () => number; log?: Log; schedule?: Schedule;
    /** Próg uwagi (ustawienie `attentionMinTurnMs`), czytany przy każdym przejściu. */
    minTurnMs?: () => number;
    /** Runda 2 (D6, `attention.ts` → `mayInterrupt`): baner tylko dla sesji z dzwonkiem albo z workflowem; dla
     *  workflowu turą jest przebieg (próg spełniony przebiegiem = baner także po krótkiej turze podsumowania). */
    interrupt?: (sid: string, turnStartedAt: number | null) => InterruptSource | null }) {
    this.prev = o.initial;
    this.notifier = o.notifier;
    this.ctx = o.ctx;
    this.now = o.now ?? Date.now;
    this.log = o.log ?? (() => undefined);
    this.schedule = o.schedule ?? defaultSchedule;
    this.minTurnMs = o.minTurnMs ?? (() => NOTICE_LIMITS.longTurnMs);
    this.interrupt = o.interrupt ?? null;
  }

  /** Subskrybent SessionStore.onChange. Nigdy nie rzuca; wysyłka w tle. */
  onChange(state: State, event: AgentEvent | null): void {
    const prev = this.prev;
    this.prev = state;
    if (state === prev) return;
    const eventSid = event && "sid" in event ? event.sid : null;
    for (const sid of [...this.turnStart.keys()]) if (!state.sessions[sid]) this.turnStart.delete(sid);
    for (const [sid, d] of [...this.deferred]) {
      if (!deferredStillValid(d.trigger, state.sessions[sid])) { d.cancel(); this.deferred.delete(sid); }
    }
    for (const [sid, rec] of Object.entries(state.sessions)) {
      const before = prev.sessions[sid];
      if (before === rec) continue;
      if (!isIdle(rec) && isIdle(before)) this.turnStart.set(sid, rec.lastEventAt);
      const observed = this.turnStart.get(sid) ?? null;
      let minTurnMs: number = NOTICE_LIMITS.longTurnMs;
      try { const v = this.minTurnMs(); if (typeof v === "number" && Number.isFinite(v) && v >= 0) minTurnMs = v; } catch {}
      let src: InterruptSource | null = null;
      // Początek tury (jak w noticeTrigger): zakończony workflow przerywa tylko turę, która go niosła albo podsumowała.
      if (this.interrupt) { try { src = this.interrupt(sid, turnStartOf(before, rec, observed)); } catch { src = null; } }
      // Workflow, którego przebieg trwał ≥ próg, spełnia warunek tury (D6) — krótka tura podsumowania nie wycisza.
      if (src && src.workflowMs !== null && attentionWorthy(src.workflowMs, minTurnMs)) minTurnMs = 0;
      if (!noticeTrigger(before, rec, event?.kind ?? null, observed, minTurnMs)) continue;
      // WP-FOLLOW-CUSTOMIZE (§9 P1 → B): baner tylko sesji śledzonej (wprost albo przez grupę); sam workflow nie przerywa.
      if (this.interrupt && (!src || !src.bell)) { this.log("notify.muted", { reason: "no-bell" }); continue; }
      let ctx: NoticeContext;
      try { ctx = this.ctx(rec); } catch { continue; }
      const r = decideNotice({ prev: before, next: rec, eventKind: event?.kind ?? null, eventSid, observedTurnStart: observed,
        minTurnMs, now: this.now(), ctx, limits: this.limits });
      this.apply(sid, r);
    }
  }

  /** Odpina timery odroczonych banerów (stop DockCore). */
  dispose(): void {
    for (const d of this.deferred.values()) d.cancel();
    this.deferred.clear();
  }

  private apply(sid: string, r: DecideNoticeResult): void {
    this.limits = r.limits;
    if (r.notice) {
      void this.notifier.notify(r.notice).catch(() => undefined);
      return;
    }
    if (r.reason === "rate-session" && r.deferred) {
      this.deferred.get(sid)?.cancel();
      const { trigger, at } = r.deferred;
      const cancel = this.schedule(() => this.fireDeferred(sid, trigger), Math.max(0, at - this.now()));
      this.deferred.set(sid, { trigger, cancel });
    }
    if (r.reason !== "none" && r.reason !== "not-hook" && r.reason !== "dup") this.log("notify.muted", { reason: r.reason });
  }

  private fireDeferred(sid: string, trigger: NoticeTrigger): void {
    const d = this.deferred.get(sid);
    if (!d || d.trigger !== trigger) return;
    this.deferred.delete(sid);
    const rec = this.prev.sessions[sid];
    if (!deferredStillValid(trigger, rec)) return;
    let ctx: NoticeContext;
    try { ctx = this.ctx(rec!); } catch { return; }
    this.apply(sid, gateNotice(trigger, rec!, this.now(), ctx, this.limits));
  }
}
