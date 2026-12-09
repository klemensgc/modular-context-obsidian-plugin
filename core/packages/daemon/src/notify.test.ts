/** Krok 12: polityka powiadomień (wyzwalacze, dedup, wyciszenia, limity, restored), argv osascript,
 *  brak treści w banerze, MacBannerNotifier z wstrzykniętym run, zaślepka Telegrama, kontroler. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  bannerArgv, decideNotice, deferredStillValid, emptyNoticeLimits, MacBannerNotifier, NoticeController, noticeTrigger,
  routineNotice, ROUTINE_MESSAGE, TelegramNotifier,
  NOTICE_LIMITS, type DockNotice, type NoticeContext, type NoticeKind, type NoticeLimits,
} from "./notify";
import { emptyState, reduce, type AgentEvent, type SessionRec, type State } from "./state";
import { SessionStore } from "./session-store";

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
const SID2 = "bbbbbbbb-3456-7890-abcd-ef1234567890";
const T0 = 1_800_000_000_000;
const MIN = 60_000;
const OPEN: NoticeContext = { enabled: true, viewerActive: false, ownerIdleMs: 600_000, terminalFocused: false };

type Hook = Extract<AgentEvent, { sid: string }>;
type Dist<T> = T extends unknown ? Omit<T, "sid" | "agent" | "cwd"> & { sid?: string; agent?: "claude" | "codex"; cwd?: string | null } : never;
const ev = (e: Dist<Hook>): AgentEvent => ({ sid: SID, agent: "claude", cwd: "/Users/x/projekt-tajny/repo", ...e } as AgentEvent);
const start = (at = T0, sid = SID) => ev({ kind: "session.start", at, source: "startup", sid });
const prompt = (at: number, sid = SID) => ev({ kind: "prompt", at, sid });

/** Przejście: stan po `before`, potem `event` → {prev, next, eventKind}. */
function step(before: AgentEvent[], event: AgentEvent, sid = SID) {
  let state: State = emptyState();
  for (const e of before) state = reduce(state, e);
  const prev = state.sessions[sid];
  const next = reduce(state, event).sessions[sid];
  return { prev, next, eventKind: event.kind };
}

/** `minTurnMs` domyślnie 0 = bez progu uwagi (zachowanie sprzed UX1 P4) — testy wyzwalaczy, dedupu, wyciszeń i limitów
 *  używają tur kilkusekundowych. Próg sprawdzają osobne testy („próg uwagi”). */
function decide(s: { prev?: SessionRec; next: SessionRec; eventKind: AgentEvent["kind"] | null },
  ctx: Partial<NoticeContext> = {}, limits: NoticeLimits = emptyNoticeLimits(), now = T0 + 10 * MIN, minTurnMs = 0) {
  return decideNotice({ ...s, now, ctx: { ...OPEN, ...ctx }, limits, minTurnMs });
}
const REAL = NOTICE_LIMITS.longTurnMs;

const working = [start(), prompt(T0 + 1000)];

test("wyzwalacze: Ask → pyta, Plan → plan do akceptacji, PermissionRequest → zgoda na narzędzie, needs_input → czeka", () => {
  const ask = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "req-1", toolName: "AskUserQuestion", toolUseId: "tu-1" })));
  assert.equal(ask.reason, "sent");
  assert.deepEqual(ask.notice, { key: `${SID}|r|req-1`, sid: SID, agent: "claude", kind: "ask", title: "repo", subtitle: "pyta", message: "Claude Code" });
  const plan = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "req-2", toolName: "ExitPlanMode" })));
  assert.equal(plan.notice?.subtitle, "plan do akceptacji");
  const perm = decide(step(working, ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" })));
  assert.equal(perm.notice?.kind, "permission");
  assert.equal(perm.notice?.subtitle, "zgoda na narzędzie Bash");
  const permRev = step(working, ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" })).next.rev;
  assert.equal(perm.notice!.key, `${SID}|w|${T0 + 2000}|${permRev}`, "klucz: znacznik zdarzenia wejścia + rewizja rekordu, bez nazwy narzędzia");
  const weird = decide(step(working, ev({ kind: "permission.shown", at: T0 + 2000, toolName: "mcp__x__\"; do shell script" })));
  assert.equal(weird.notice?.subtitle, "zgoda na narzędzie", "nazwa spoza białej listy znaków jest pomijana");
  const input = decide(step(working, ev({ kind: "notification", at: T0 + 2000, type: "agent_needs_input" })));
  assert.equal(input.notice?.kind, "input");
  assert.equal(input.notice?.subtitle, "czeka na odpowiedź");
  const codex = decide(step([start(T0, SID), prompt(T0 + 1000)].map((e) => ({ ...e, agent: "codex" }) as AgentEvent),
    { ...ev({ kind: "codex.permission", at: T0 + 2000, toolName: "exec" }), agent: "codex" } as AgentEvent));
  assert.equal(codex.notice?.message, "Codex");
});

test("wyzwalacze: Stop po turze ≥ progu uwagi (60 s, UX1 P4) → skończył (z długością tury); krótsza tura nic; StopFailure → błąd: klasa", () => {
  assert.equal(NOTICE_LIMITS.longTurnMs, 60_000, "próg uwagi = minuta (wcześniej 2 min)");
  const long = decide(step(working, ev({ kind: "stop", at: T0 + 1000 + 3 * MIN, messageHead: "TAJNE" })), {}, undefined, undefined, REAL);
  assert.equal(long.reason, "sent");
  assert.deepEqual([long.notice?.kind, long.notice?.subtitle, long.notice?.message], ["done", "skończył", "Claude Code · tura 3 min"]);
  assert.equal(long.notice?.key, `${SID}|s|${T0 + 1000 + 3 * MIN}`);
  assert.equal(decide(step(working, ev({ kind: "stop", at: T0 + 1000 + REAL - 1 })), {}, undefined, undefined, REAL).reason, "none");
  assert.equal(decide(step(working, ev({ kind: "stop", at: T0 + 1000 + REAL })), {}, undefined, undefined, REAL).reason, "sent", "równo próg = budzi");
  const fail = decide(step(working, ev({ kind: "stop.failure", at: T0 + 5000, error: "rate_limit" })));
  assert.deepEqual([fail.notice?.kind, fail.notice?.subtitle], ["error", "błąd: rate_limit"]);
  const odd = decide(step(working, ev({ kind: "stop.failure", at: T0 + 5000, error: "błąd z treścią odpowiedzi" })));
  assert.equal(odd.notice?.subtitle, "błąd: nieznany");
  // Zwykłe przejścia nie wyzwalają: prompt, narzędzie, compact.
  for (const e of [prompt(T0 + 2000), ev({ kind: "tool.pre", at: T0 + 2000, toolName: "Bash" }), ev({ kind: "compact.pre", at: T0 + 2000 })]) {
    assert.equal(decide(step(working, e)).reason, "none", e.kind);
  }
});

test("dedup: ten sam requestId, blocked → waiting (passthrough), klucz zapamiętany także po disabled", () => {
  const s = step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "req-1", toolName: "Bash" }));
  const first = decide(s);
  assert.equal(first.reason, "sent");
  assert.equal(decide(s, {}, first.limits, T0 + 20 * MIN).reason, "dup");
  // passthrough tej samej decyzji: blocked → waiting bez banera.
  const pass = step([...working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "req-1", toolName: "Bash" })],
    ev({ kind: "decision.passthrough", at: T0 + 3000, requestId: "req-1" }));
  assert.equal(pass.next.phase, "waiting");
  assert.equal(noticeTrigger(pass.prev, pass.next), null);
  const muted = decide(s, { enabled: false });
  assert.equal(muted.reason, "disabled");
  assert.equal(decide(s, {}, muted.limits).reason, "dup", "wyciszony klucz nie wraca po włączeniu");
  // FIFO kluczy ma limit.
  let limits = emptyNoticeLimits();
  for (let i = 0; i < NOTICE_LIMITS.seenMax + 10; i++) {
    limits = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: `r${i}`, toolName: "Bash" })), { enabled: false }, limits).limits;
  }
  assert.equal(limits.seen.length, NOTICE_LIMITS.seenMax);
});

test("restored, phaseSrc cli, zdarzenie null i uzgadnianie nie wyzwalają (i nie zużywają klucza)", () => {
  const s = step(working, ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" }));
  for (const phaseSrc of ["restored", "cli"] as const) {
    assert.equal(decide({ ...s, next: { ...s.next, phaseSrc } }).reason, "not-hook", phaseSrc);
  }
  for (const eventKind of [null, "cli.sync", "proc.sync", "restore", "rollout.touch"] as const) {
    const r = decide({ ...s, eventKind });
    assert.equal(r.reason, "not-hook", String(eventKind));
    assert.deepEqual(r.limits.seen, []);
  }
  assert.equal(decideNotice({ ...s, eventSid: SID2, now: T0, ctx: OPEN, limits: emptyNoticeLimits(), minTurnMs: 0 }).reason, "not-hook", "hook innej sesji");
});

test("wyciszenia: widz przy idle 30 s wycisza, przy 120 s nie; fokus terminala; idle null nie wycisza", () => {
  const s = step(working, ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" }));
  assert.equal(decide(s, { viewerActive: true, ownerIdleMs: 30_000 }).reason, "viewer");
  assert.equal(decide(s, { viewerActive: true, ownerIdleMs: 120_000 }).reason, "sent");
  assert.equal(decide(s, { terminalFocused: true, ownerIdleMs: 30_000 }).reason, "focused");
  assert.equal(decide(s, { terminalFocused: true, ownerIdleMs: 61_000 }).reason, "sent");
  assert.equal(decide(s, { viewerActive: true, terminalFocused: true, ownerIdleMs: null }).reason, "sent");
});

test("limity: 1 baner na sesję na 30 s; 20 na godzinę globalnie, odblokowanie po godzinie", () => {
  const a = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "a", toolName: "Bash" })), {}, emptyNoticeLimits(), T0);
  const b = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "b", toolName: "Bash" })), {}, a.limits, T0 + 29_000);
  assert.equal(b.reason, "rate-session");
  const c = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "c", toolName: "Bash" })), {}, b.limits, T0 + 31_000);
  assert.equal(c.reason, "sent");
  let limits = emptyNoticeLimits();
  const sids = Array.from({ length: 22 }, (_, i) => `sess-${String(i).padStart(4, "0")}-xxxx`);
  const reasons: string[] = [];
  sids.forEach((sid, i) => {
    const r = decide(step([start(T0, sid), prompt(T0 + 1000, sid)], ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash", sid }), sid),
      {}, limits, T0 + i * 1000);
    limits = r.limits;
    reasons.push(r.reason);
  });
  assert.equal(reasons.filter((r) => r === "sent").length, 20);
  assert.deepEqual(reasons.slice(20), ["rate-global", "rate-global"]);
  const later = decide(step([start(T0, "late-sess-xxxx"), prompt(T0 + 1000, "late-sess-xxxx")],
    ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash", sid: "late-sess-xxxx" }), "late-sess-xxxx"), {}, limits, T0 + 3_600_001);
  assert.equal(later.reason, "sent");
});

test("bannerArgv: tekst wyłącznie w argv po `--` (snapshot)", () => {
  const n: DockNotice = { key: "k", sid: SID, agent: "claude", kind: "permission", title: "repo \" & do shell script \"rm\"",
    subtitle: "zgoda na narzędzie Bash", message: "-x Claude Code" };
  assert.deepEqual(bannerArgv(n), [
    "-e", "on run argv",
    "-e", "display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv)",
    "-e", "end run",
    "--", "-x Claude Code", "repo \" & do shell script \"rm\"", "zgoda na narzędzie Bash",
  ]);
});

test("brak treści: messageHead, detail i prompt nie trafiają do banera; znaki sterujące wycięte", () => {
  const s = step(working, ev({ kind: "stop", at: T0 + 1000 + 3 * MIN, messageHead: "TAJNE zdanie odpowiedzi" }));
  const next = { ...s.next, detail: "TAJNE", title: "TAJNY tytuł z promptu", cwd: "/x/kat\nalog\u0007" };
  const r = decide({ ...s, next });
  assert.equal(r.reason, "sent");
  const text = JSON.stringify(r.notice);
  assert.equal(text.includes("TAJN"), false, text);
  assert.equal(r.notice?.title, "kat alog");
  const waiting = step(working, ev({ kind: "notification", at: T0 + 2000, type: "agent_needs_input" }));
  const w = decide({ ...waiting, next: { ...waiting.next, detail: "TAJNE pytanie" } });
  assert.equal(JSON.stringify(w.notice).includes("TAJN"), false);
  // Bez cwd: etykieta agenta jako tytuł.
  assert.equal(decide({ ...s, next: { ...s.next, cwd: null } }).notice?.title, "Claude Code");
});

test("MacBannerNotifier: /usr/bin/osascript z argv i timeoutem 3 s; błąd połknięty, w logu tylko klasa; poza macOS no-op", async () => {
  const calls: { file: string; args: string[]; opts: { timeout: number } }[] = [];
  const logs: { event: string; fields?: Record<string, unknown> }[] = [];
  const n: DockNotice = { key: "k", sid: SID, agent: "claude", kind: "done", title: "repo", subtitle: "skończył", message: "Claude Code" };
  const ok = new MacBannerNotifier({ platform: "darwin", run: async (file, args, opts) => { calls.push({ file, args, opts }); }, log: (event, fields) => logs.push({ event, fields }) });
  await ok.notify(n);
  assert.deepEqual(calls, [{ file: "/usr/bin/osascript", args: bannerArgv(n), opts: { timeout: 3000 } }]);
  const failing = new MacBannerNotifier({ platform: "darwin", log: (event, fields) => logs.push({ event, fields }),
    run: async () => { throw Object.assign(new Error("execution error: repo skończył (-1743)"), { code: "ETIMEDOUT" }); } });
  await failing.notify(n);
  assert.deepEqual(logs, [{ event: "notify.sent", fields: { kind: "done" } }, { event: "notify.error", fields: { code: "ETIMEDOUT" } }]);
  const linux = new MacBannerNotifier({ platform: "linux", run: async () => { throw new Error("nie powinno"); } });
  await linux.notify(n);
  await new TelegramNotifier().notify(n);
});

test("baner rutyny (K0-27, spec D2 v2 §7.3): kind routine, tytuł moduleONE, podtytuł = etykieta projektu, treść pl/en; bez tytułu rutyny i szablonu", async () => {
  const pl = routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "modular-context", language: "pl" });
  assert.deepEqual(pl, { key: "rt:rt_4f9a1c2b7d3e:2026-10-27", sid: "", agent: "claude", kind: "routine",
    title: "moduleONE", subtitle: "modular-context", message: "Pora na rutynę" });
  const en = routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "modular-context", language: "en" });
  assert.equal(en.message, ROUTINE_MESSAGE.en);
  assert.equal(en.message, "A routine is due");
  assert.equal(routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "x", language: "de" }).message, "Pora na rutynę", "nieznany język → pl");
  // Brak tytułu rutyny i szablonu w żadnym polu: wejście ich nie ma, więc nie da się ich podać przez pomyłkę.
  const smuggled = routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "proj\nTAJNE\u0007",
    language: "pl", ...({ title: "TAJNY tytuł rutyny", template: "TAJNY szablon" } as object) } as Parameters<typeof routineNotice>[0]);
  assert.equal(smuggled.title, "moduleONE");
  assert.equal(smuggled.subtitle, "proj TAJNE", "etykieta jednoliniowa, znaki sterujące wycięte");
  assert.ok(!JSON.stringify(smuggled).includes("TAJNY"));
  assert.equal(routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "", language: "pl" }).subtitle, "moduleONE");
  assert.equal(routineNotice({ routineId: "rt_4f9a1c2b7d3e", slot: "2026-10-27", projectLabel: "a".repeat(200), language: "pl" }).subtitle.length, 64);
  // Tekst do osascript wyłącznie w argv; MacBannerNotifier loguje sam rodzaj.
  assert.deepEqual(bannerArgv(pl).slice(-4), ["--", "Pora na rutynę", "moduleONE", "modular-context"]);
  const logs: { event: string; fields?: Record<string, unknown> }[] = [];
  await new MacBannerNotifier({ platform: "darwin", run: async () => undefined, log: (event, fields) => logs.push({ event, fields }) }).notify(pl);
  assert.deepEqual(logs, [{ event: "notify.sent", fields: { kind: "routine" } }]);
  // Rodzaj `routine` nie powstaje z rekordu sesji i nigdy nie jest odraczany limitem sesji.
  const kinds: NoticeKind[] = [];
  for (const e of [ev({ kind: "decision.requested", at: T0 + 2000, requestId: "r", toolName: "Bash" }), ev({ kind: "stop", at: T0 + 5 * MIN }),
    ev({ kind: "notification", at: T0 + 2000, type: "agent_needs_input" })]) {
    const t = noticeTrigger(step(working, e).prev, step(working, e).next, e.kind);
    if (t) kinds.push(t.kind);
  }
  assert.ok(kinds.length > 0 && !kinds.includes("routine"));
  const rec = step(working, ev({ kind: "stop", at: T0 + 5 * MIN })).next;
  assert.equal(deferredStillValid({ key: "rt:x", kind: "routine", tool: null, turnStart: null }, rec), false);
});

/** Kontroler na prawdziwym SessionStore z zegarem z czasu zdarzeń i ręcznym planistą timerów. */
/** `minTurnMs` domyślnie 0 (bez progu, jak przed UX1 P4); P3 i testy progu podają prawdziwy. */
function rig(ctx: () => NoticeContext = () => OPEN, minTurnMs: number = 0) {
  const sent: DockNotice[] = [];
  let now = T0;
  const timers: { fn: () => void; at: number; cancelled: boolean }[] = [];
  const store = new SessionStore();
  const controller = new NoticeController({ initial: store.state, notifier: { notify: async (n) => { sent.push(n); } }, ctx,
    minTurnMs: () => minTurnMs, now: () => now, schedule: (fn, ms) => { const t = { fn, at: now + ms, cancelled: false }; timers.push(t); return () => { t.cancelled = true; }; } });
  const off = store.onChange((state, info) => controller.onChange(state, info.event));
  const d = (e: AgentEvent) => { now = e.at; store.dispatch(e); };
  /** Przesuwa zegar i odpala dojrzałe, nieodwołane timery. */
  const tick = (to: number) => {
    now = to;
    for (const t of timers.splice(0)) { if (t.cancelled) continue; if (t.at <= to) t.fn(); else timers.push(t); }
  };
  return { sent, d, tick, timers, store, controller, off };
}

test("NoticeController na SessionStore: baner po hooku, Stop w oknie limitu odroczony, nic po wczytaniu migawki, odpięcie", () => {
  const r = rig();
  r.d(start());
  r.d(prompt(T0 + 1000));
  r.d(ev({ kind: "permission.shown", at: T0 + 3 * MIN, toolName: "Bash" }));
  r.d(ev({ kind: "tool.post", at: T0 + 3 * MIN + 1000, toolName: "Bash", failed: false }));
  r.d(ev({ kind: "stop", at: T0 + 3 * MIN + 10_000 }));
  assert.deepEqual(r.sent.map((n) => n.kind), ["permission"], "skończył w oknie 30 s tej sesji czeka");
  r.tick(T0 + 3 * MIN + 29_000);
  assert.equal(r.sent.length, 1);
  r.tick(T0 + 3 * MIN + 31_000);
  assert.deepEqual(r.sent.map((n) => n.kind), ["permission", "done"], "odroczony baner po oknie, sesja nadal bezczynna");
  r.d({ kind: "cli.sync", at: T0 + 5 * MIN, sessions: [{ sid: SID2, state: "blocked", name: null, cwd: "/w", kind: "interactive", startedAt: T0 }] });
  assert.equal(r.sent.length, 2, "sesja z CLI nie wyzwala");
  r.off();
  r.controller.dispose();
  r.d(ev({ kind: "notification", at: T0 + 6 * MIN, type: "agent_needs_input" }));
  assert.equal(r.sent.length, 2, "po odpięciu cisza");
});

// ── review kroku 10/12: przypadki z sondy recenzenta (P1–P7) ──────────────────

test("P1/P4: dwie zgody w jednej turze (tablica zamknięta, bez tool_use_id) → dwa banery", () => {
  for (const [enter, subtitle] of [
    [(at: number) => ev({ kind: "permission.shown", at, toolName: "Bash" }), "zgoda na narzędzie Bash"],
    [(at: number) => ev({ kind: "notification", at, type: "permission_prompt" }), "zgoda na narzędzie"],
  ] as const) {
    const r = rig();
    r.d(start());
    r.d(prompt(T0 + 1000));
    r.d(enter(T0 + 2000));
    r.d(ev({ kind: "tool.post", at: T0 + MIN, toolName: "Bash", failed: false }));
    r.d(enter(T0 + 5 * MIN));
    assert.deepEqual(r.sent.map((n) => n.subtitle), [subtitle, subtitle]);
    assert.notEqual(r.sent[0].key, r.sent[1].key);
    // Powtórka tego samego dialogu (waiting → waiting) nie daje trzeciego banera.
    r.d(ev({ kind: "notification", at: T0 + 5 * MIN + 1000, type: "permission_prompt" }));
    assert.equal(r.sent.length, 2);
  }
});

test("P2: Codex — dwie zgody na to samo narzędzie w jednej turze → dwa banery", () => {
  const r = rig();
  const cx = (e: AgentEvent) => ({ ...e, agent: "codex" }) as AgentEvent;
  r.d(cx(start()));
  r.d(cx(prompt(T0 + 1000)));
  r.d(cx(ev({ kind: "codex.permission", at: T0 + 2000, toolName: "Bash" })));
  r.d(cx(ev({ kind: "tool.post", at: T0 + MIN, toolName: "Bash", failed: false })));
  r.d(cx(ev({ kind: "codex.permission", at: T0 + 5 * MIN, toolName: "Bash" })));
  assert.equal(r.sent.length, 2);
  assert.deepEqual(r.sent.map((n) => n.message), ["Codex", "Codex"]);
});

test("P3: tura bez promptu po Stopie liczona od wyjścia z idle, nie od starego promptu", () => {
  const r = rig(undefined, REAL);
  r.d(start());
  r.d(prompt(T0 + 1000));
  r.d(ev({ kind: "stop", at: T0 + 30_000 }));
  r.d(ev({ kind: "tool.pre", at: T0 + 30 * MIN, toolName: "Bash" }));
  r.d(ev({ kind: "stop", at: T0 + 30 * MIN + 20_000 }));
  assert.equal(r.sent.length, 0, "krótka tura (20 s) po wybudzeniu");
  // Długa tura po wybudzeniu: baner z długością liczoną od wybudzenia.
  r.d(ev({ kind: "tool.pre", at: T0 + 60 * MIN, toolName: "Bash" }));
  r.d(ev({ kind: "stop", at: T0 + 65 * MIN }));
  assert.deepEqual(r.sent.map((n) => n.message), ["Claude Code · tura 5 min"]);
  // Czysta polityka bez kontrolera: początek tury nie wcześniej niż poprzedni Stop.
  const s = step([...working, ev({ kind: "stop", at: T0 + 30_000 }), ev({ kind: "tool.pre", at: T0 + 30 * MIN, toolName: "Bash" })],
    ev({ kind: "stop", at: T0 + 31 * MIN }));
  const pure = decide(s, {}, undefined, undefined, REAL);
  assert.equal(pure.notice?.message, "Claude Code · tura 31 min", "bez obserwacji: max(prompt, poprzedni Stop)");
  assert.equal(decide(s.prev ? { ...s, prev: { ...s.prev, lastStop: { at: T0 + 30 * MIN + 30_000, messageHead: null } } } : s,
    {}, undefined, undefined, REAL).reason, "none");
});

test("P5: AskUserQuestion / ExitPlanMode przy zamkniętej tablicy (tool.pre + Notification) → pyta / plan", () => {
  for (const [tool, subtitle] of [["AskUserQuestion", "pyta"], ["ExitPlanMode", "plan do akceptacji"]] as const) {
    const r = rig();
    r.d(start());
    r.d(prompt(T0 + 1000));
    r.d(ev({ kind: "tool.pre", at: T0 + 2000, toolName: tool }));
    r.d(ev({ kind: "notification", at: T0 + 3000, type: "permission_prompt" }));
    assert.deepEqual(r.sent.map((n) => n.subtitle), [subtitle]);
  }
});

test("P6: oczekiwanie zatrzymane limitem sesji wraca po oknie, jeśli dialog trwa; przepada, gdy rozstrzygnięty", () => {
  const r = rig();
  r.d(start());
  r.d(prompt(T0 + 1000));
  r.d(ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" }));
  r.d(ev({ kind: "tool.post", at: T0 + 3000, toolName: "Bash", failed: false }));
  r.d(ev({ kind: "permission.shown", at: T0 + 20_000, toolName: "Edit" }));
  assert.equal(r.sent.length, 1);
  r.tick(T0 + 32_000);
  assert.deepEqual(r.sent.map((n) => n.subtitle), ["zgoda na narzędzie Bash", "zgoda na narzędzie Edit"]);
  // Rozstrzygnięty przed końcem okna: nic.
  r.d(ev({ kind: "tool.post", at: T0 + 33_000, toolName: "Edit", failed: false }));
  r.d(ev({ kind: "permission.shown", at: T0 + 40_000, toolName: "Write" }));
  r.d(ev({ kind: "tool.post", at: T0 + 45_000, toolName: "Write", failed: false }));
  r.tick(T0 + 70_000);
  assert.equal(r.sent.length, 2);
  assert.ok(r.timers.every((t) => t.cancelled || t.at > T0 + 70_000), "timer odwołany przy wyjściu z oczekiwania");
  // Czysta polityka: limit sesji nie oznacza klucza jako obsłużonego.
  const a = decide(step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "a", toolName: "Bash" })), {}, emptyNoticeLimits(), T0);
  const sb = step(working, ev({ kind: "decision.requested", at: T0 + 2000, requestId: "b", toolName: "Bash" }));
  const b = decide(sb, {}, a.limits, T0 + 10_000);
  assert.equal(b.reason, "rate-session");
  assert.equal(b.deferred?.at, T0 + NOTICE_LIMITS.perSessionMs);
  assert.equal(b.limits.seen.includes(`${SID}|r|b`), false);
  assert.equal(decide(sb, {}, b.limits, T0 + 31_000).reason, "sent");
});

test("P7: ta sama klasa StopFailure w kolejnej turze bez promptu → drugi baner; nieaktualny hookError nie wyzwala", () => {
  const r = rig();
  r.d(start());
  r.d(prompt(T0 + 1000));
  r.d(ev({ kind: "stop.failure", at: T0 + 2000, error: "rate_limit" }));
  r.d(ev({ kind: "tool.pre", at: T0 + 10 * MIN, toolName: "Bash" }));
  r.d(ev({ kind: "stop.failure", at: T0 + 11 * MIN, error: "rate_limit" }));
  assert.deepEqual(r.sent.map((n) => n.subtitle), ["błąd: rate_limit", "błąd: rate_limit"]);
  // Powtórka StopFailure w bezczynności (idle → idle): bez banera.
  r.d(ev({ kind: "stop.failure", at: T0 + 12 * MIN, error: "rate_limit" }));
  assert.equal(r.sent.length, 2);
  // Zwykły Stop przy wiszącym hookError z poprzedniej tury: ani błąd, ani (krótka tura) skończył.
  r.d(ev({ kind: "tool.pre", at: T0 + 20 * MIN, toolName: "Bash" }));
  r.d(ev({ kind: "stop", at: T0 + 20 * MIN + 5000 }));
  assert.equal(r.sent.length, 2);
});

// ── UX1 P4: próg uwagi (minuta, „jak wygaszacz”) ─────────────────────────────

test("próg uwagi: tura 20 s → bez banera „czeka” i „skończył”; tura 90 s → oba; nieznany początek tury przy oczekiwaniu = baner", () => {
  // Czysta polityka z domyślnym progiem (60 s).
  const ask20 = step(working, ev({ kind: "decision.requested", at: T0 + 1000 + 20_000, requestId: "q20", toolName: "AskUserQuestion", toolUseId: "t20" }));
  assert.equal(noticeTrigger(ask20.prev, ask20.next, ask20.eventKind), null, "pytanie po 20 s tury");
  assert.equal(decide(ask20, {}, undefined, undefined, REAL).reason, "none");
  const ask90 = step(working, ev({ kind: "decision.requested", at: T0 + 1000 + 90_000, requestId: "q90", toolName: "AskUserQuestion", toolUseId: "t90" }));
  assert.equal(decide(ask90, {}, undefined, undefined, REAL).reason, "sent", "pytanie po 90 s tury");
  assert.equal(decide(step(working, ev({ kind: "stop", at: T0 + 1000 + 20_000 })), {}, undefined, undefined, REAL).reason, "none", "stop po 20 s");
  assert.equal(decide(step(working, ev({ kind: "stop", at: T0 + 1000 + 90_000 })), {}, undefined, undefined, REAL).reason, "sent", "stop po 90 s");
  // Bez promptu i bez obserwacji (demon wstał w trakcie tury): oczekiwanie daje baner jak dawniej.
  const blind = step([start()], ev({ kind: "permission.shown", at: T0 + 2000, toolName: "Bash" }));
  assert.equal(blind.prev?.turnStartedAt ?? null, null);
  assert.equal(decide(blind, {}, undefined, undefined, REAL).reason, "sent");
});

test("polecenie w tle: tura 10 min zakończona Stopem z background_tasks[running] → „skończył” dokładnie raz; tura <task-notification> nie daje drugiego i nie unieważnia pierwszego", () => {
  let s: State = reduce(reduce(emptyState(), start()), prompt(T0 + 1000));
  const fired: NoticeKind[] = [];
  const apply = (e: AgentEvent) => {
    const prev = s.sessions[SID];
    s = reduce(s, e);
    const tr = noticeTrigger(prev, s.sessions[SID], e.kind, null, REAL);
    if (tr) fired.push(tr.kind);
    return tr;
  };
  const first = apply(ev({ kind: "stop", at: T0 + 1000 + 10 * MIN, messageHead: "started", background: 1 }));
  assert.equal(first?.kind, "done");
  // Claude Code sam zaczyna turę <task-notification> po końcu polecenia; trwa ~1 s.
  apply(prompt(T0 + 1000 + 10 * MIN + 20_000));
  assert.equal(deferredStillValid(first!, s.sessions[SID]), true, "odroczony baner pierwszego Stopu przeżywa tę turę");
  assert.equal(deferredStillValid(first!, reduce(s, ev({ kind: "permission.shown", at: T0 + 1000 + 10 * MIN + 20_500, toolName: "Bash" })).sessions[SID]),
    false, "sesja czeka na zgodę: odroczony „skończył” przepada");
  apply(ev({ kind: "stop", at: T0 + 1000 + 10 * MIN + 21_000, messageHead: "done" }));
  assert.deepEqual(fired, ["done"]);
});

test("próg uwagi w NoticeController: krótka tura (/effort, szybka odpowiedź) cicho, długa budzi; próg czytany przy każdym przejściu", () => {
  let min = REAL;
  const sent: DockNotice[] = [];
  let now = T0;
  const store = new SessionStore();
  const c = new NoticeController({ initial: store.state, notifier: { notify: async (n) => { sent.push(n); } }, ctx: () => OPEN,
    minTurnMs: () => min, now: () => now, schedule: () => () => undefined });
  store.onChange((state, info) => c.onChange(state, info.event));
  const d = (e: AgentEvent) => { now = e.at; store.dispatch(e); };
  d(start());
  d(prompt(T0 + 1000));
  d(ev({ kind: "stop", at: T0 + 21_000 }));
  assert.equal(sent.length, 0, "tura 20 s");
  d(prompt(T0 + 10 * MIN));
  d(ev({ kind: "stop", at: T0 + 10 * MIN + 90_000 }));
  assert.deepEqual(sent.map((n) => n.kind), ["done"], "tura 90 s");
  min = 0;
  d(prompt(T0 + 30 * MIN));
  d(ev({ kind: "stop", at: T0 + 30 * MIN + 5_000 }));
  assert.equal(sent.length, 2, "próg 0 = każda tura (ustawienie attentionMinTurnMs)");
  c.dispose();
});
