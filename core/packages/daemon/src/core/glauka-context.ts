/** Kontekst dla modelu Glauki (WP-GLAUKA-ROZMOWA §3.2): skrót dnia z dziennika, stan „teraz”, log agenta, wątek.
 *  Budżety znaków liczone po maskowaniu; całe wejście ≤ 12 000 znaków. Czyste funkcje (deterministyczne). */
import type { DockAgent } from "./dock-server";
import { clip, durWords, hhmm, shiftDay, weekdayOf, workDay, type JournalEntry } from "./journal";
import { maskText } from "./journal-mask";
import type { AskHint, GlaukaLang } from "./glauka-intent";
import type { JournalDayState } from "./journal-backfill";
import type { SuggestRow } from "./glauka-policy";
import type { GlaukaThread } from "./glauka-thread";

export const JOURNAL_BUDGET = 6000;
export const NOW_BUDGET = 1800;
export const NOW_ROWS = 12;
export const AGENT_LOG_BUDGET = 2500;
export const THREAD_BUDGET = 1500;
export const THREAD_IN_CONTEXT = 6;
export const INPUT_BUDGET = 12000;

// ── skrót dnia ───────────────────────────────────────────────────────────────────────────────────

interface Group {
  key: string; name: string; project: string | null; first: number; last: number;
  prompts: { at: number; text: string; by?: string }[];
  turns: number; lastText: string; lastAt: number | null; failed: { at: number; text: string } | null;
  commits: { hash: string; subject: string }[]; links: { kind: string; title: string }[]; files: string[];
  questions: { at: number; text: string; options: string[] }[];
}

const q = (s: string) => `"${s.replace(/"/g, "'")}"`;
const resultsCount = (g: Group) => g.commits.length + g.links.length + g.files.length;

function groups(entries: readonly JournalEntry[]): { list: Group[]; workflows: JournalEntry[]; actions: JournalEntry[] } {
  const map = new Map<string, Group>();
  const workflows: JournalEntry[] = [];
  const actions: JournalEntry[] = [];
  for (const e of [...entries].sort((a, b) => a.at - b.at)) {
    if (e.kind === "workflow") { workflows.push(e); continue; }
    if (e.kind === "glauka") { if (/^(Sent|Answered|Stopped|Opened|Followed)\b/.test(e.text)) actions.push(e); continue; }
    const key = e.sid ?? `name:${e.agent}`;
    let g = map.get(key);
    if (!g) {
      g = { key, name: e.agent, project: e.project, first: e.at, last: e.at, prompts: [], turns: 0, lastText: "", lastAt: null, failed: null,
        commits: [], links: [], files: [], questions: [] };
      map.set(key, g);
    }
    g.last = Math.max(g.last, e.at);
    if (e.kind === "prompt") g.prompts.push({ at: e.at, text: e.text, ...(e.by && e.by !== "owner" ? { by: e.by } : {}) });
    else if (e.kind === "turn") {
      if (e.outcome !== "summary" && e.outcome !== "seen") g.turns++;
      if (e.text) { g.lastText = e.text; g.lastAt = e.at; }
      if (e.outcome === "failed") g.failed = { at: e.at, text: e.text };
      else if (g.failed && e.at > g.failed.at) g.failed = null;
      for (const c of e.commits ?? []) if (!g.commits.some((x) => x.hash === c.hash)) g.commits.push(c);
      for (const l of e.links ?? []) if (!g.links.some((x) => x.title === l.title && x.kind === l.kind)) g.links.push({ kind: l.kind, title: l.title });
      for (const f of e.files ?? []) if (!g.files.includes(f)) g.files.push(f);
    } else if (e.kind === "question") g.questions.push({ at: e.at, text: e.text, options: e.options ?? [] });
    else if (e.kind === "answer") g.questions = g.questions.filter((x) => x.at > e.at);
  }
  return { list: [...map.values()].sort((a, b) => a.first - b.first), workflows, actions };
}

interface Cut { files: boolean; promptsKeep: number; collapsed: Set<string>; lastMax: number }

function renderGroup(g: Group, cut: Cut, tz?: string): string {
  const span = g.first === g.last ? hhmm(g.first, tz) : `${hhmm(g.first, tz)}–${hhmm(g.last, tz)}`;
  const res: string[] = [];
  for (const c of g.commits.slice(0, 5)) res.push(`commit ${c.hash} ${q(c.subject)}`);
  for (const l of g.links.slice(0, 5)) res.push(l.kind === "pr" ? `PR ${l.title}` : l.kind === "artifact" ? `artifact ${q(l.title)}` : `link ${q(l.title)}`);
  const name = g.project && g.project !== g.name ? `${g.name} (${g.project})` : g.name;
  if (cut.collapsed.has(g.key)) {
    const bits = [`${g.turns} turn${g.turns === 1 ? "" : "s"} ${span}`];
    if (g.commits.length) bits.push(`${g.commits.length} commit${g.commits.length === 1 ? "" : "s"}`);
    if (g.links.length) bits.push(g.links.map((l) => (l.kind === "pr" ? `PR ${l.title}` : l.kind)).slice(0, 3).join(", "));
    if (g.questions.length) bits.push("question open");
    if (g.failed) bits.push("last turn failed");
    if (g.lastText) bits.push(`last: ${clip(g.lastText, Math.min(cut.lastMax, 80))}`);
    return `${name}: ${bits.join(", ")}`;
  }
  const lines = [`${name} · ${span} · ${g.turns} turn${g.turns === 1 ? "" : "s"}`];
  const prompts = g.prompts.slice(-Math.min(3, cut.promptsKeep));
  const promptMax = cut.promptsKeep >= 3 ? 200 : 160;
  for (const p of prompts) lines.push(`- ${hhmm(p.at, tz)} prompt${p.by ? ` (by ${p.by})` : ""}: ${q(clip(p.text, promptMax))}`);
  if (g.prompts.length > prompts.length) lines.push(`- ${g.prompts.length - prompts.length} earlier prompt(s)`);
  if (g.lastText) lines.push(`- ${g.lastAt !== null ? hhmm(g.lastAt, tz) + " " : ""}result: ${clip(g.lastText, cut.lastMax)}`);
  if (g.failed) lines.push(`- ${hhmm(g.failed.at, tz)} turn FAILED${g.failed.text ? ": " + clip(g.failed.text, 120) : ""}`);
  if (!cut.files && g.files.length) res.push(`files: ${g.files.slice(0, 5).join(", ")}${g.files.length > 5 ? ` (+${g.files.length - 5})` : ""}`);
  if (res.length) lines.push(`- outputs: ${res.join("; ")}`);
  for (const x of g.questions.slice(-2)) lines.push(`- ${hhmm(x.at, tz)} asked the owner (no answer yet): ${q(clip(x.text, 200))}${x.options.length ? ` options: ${x.options.join(" / ")}` : ""}`);
  return lines.join("\n");
}

function renderAll(day: string, state: string, gs: Group[], workflows: JournalEntry[], actions: JournalEntry[], cut: Cut, tz?: string): string {
  const parts = [`Work day ${day} (journal: ${state})`];
  if (!gs.length && !workflows.length) parts.push("No journal entries for this day.");
  for (const g of gs) parts.push(renderGroup(g, cut, tz));
  if (workflows.length) parts.push("Workflows:\n" + workflows.slice(-6).map((w) => `- ${hhmm(w.at, tz)} ${clip(w.text, 140)}${w.durMs ? ` (${durWords(w.durMs)})` : ""}`).join("\n"));
  if (actions.length) parts.push("Done from Glauka:\n" + actions.slice(-4).map((a) => `- ${hhmm(a.at, tz)} ${clip(a.text, 100)}`).join("\n"));
  return parts.join("\n");
}

/** Skrót dnia ≤ `limit` (deterministyczny). Kolejność cięcia: pliki → starsze prompty → zwinięcie agentów do jednej linii
 *  (najpierw bez wyników i z najmniejszą liczbą tur) → krótsze zdania → twarde ucięcie po liniach. Agent z wynikiem zostaje
 *  co najmniej jedną linią. */
export function journalDigest(day: string, entries: readonly JournalEntry[], opts: { limit?: number; state?: string; tz?: string } = {}): string {
  const limit = opts.limit ?? JOURNAL_BUDGET;
  const state = opts.state ?? (entries.length ? "ok" : "empty");
  const { list, workflows, actions } = groups(entries.map((e) => ({ ...e, text: maskText(e.text) })));
  const cut: Cut = { files: false, promptsKeep: 3, collapsed: new Set(), lastMax: 200 };
  const render = () => renderAll(day, state, list, workflows, actions, cut, opts.tz);
  let out = render();
  if (out.length <= limit) return out;
  cut.files = true; out = render(); if (out.length <= limit) return out;
  cut.promptsKeep = 1; out = render(); if (out.length <= limit) return out;
  const order = [...list].sort((a, b) => (resultsCount(a) > 0 ? 1 : 0) - (resultsCount(b) > 0 ? 1 : 0) || a.turns - b.turns || a.first - b.first);
  for (const g of order) { cut.collapsed.add(g.key); out = render(); if (out.length <= limit) return out; }
  cut.lastMax = 40; out = render(); if (out.length <= limit) return out;
  // Twarde ucięcie po liniach: najpierw linie agentów bez wyników od końca listy.
  const lines = out.split("\n");
  while (lines.join("\n").length > limit - 30 && lines.length > 1) {
    const idx = [...lines.keys()].reverse().find((i) => i > 0 && !/commit|PR|artifact/.test(lines[i]));
    lines.splice(idx ?? lines.length - 1, 1);
  }
  lines.push(`(+ more activity not shown)`);
  return lines.join("\n").slice(0, limit);
}

/** Znacznik dnia wpisu względem dnia roboczego `today`: „today”, „yesterday” albo „Mon 03-10”. Bez `today` = pusty. */
function dayTag(at: number, today: string | undefined, tz?: string): string {
  if (!today) return "";
  const d = workDay(at, tz);
  if (d === today) return "today";
  if (d === shiftDay(today, -1)) return "yesterday";
  return `${WEEKDAY_EN[weekdayOf(d)]?.slice(0, 3) ?? ""} ${d.slice(5)}`.trim();
}

/** Log jednego agenta (wpisy z 48 h) ≤ limit, od najstarszego do najnowszego, najnowsze zostają. Każdy wpis niesie dzień
 *  roboczy („today 12:30”, „yesterday 16:00”) — sama godzina myliła model, który brał wczorajszy wpis za dzisiejszy. */
export function agentLogText(entries: readonly JournalEntry[], tz?: string, limit = AGENT_LOG_BUDGET, today?: string): string {
  const lines = [...entries].sort((a, b) => a.at - b.at).map((e) => {
    const tag = dayTag(e.at, today, tz);
    const t = `${tag ? tag + " " : ""}${hhmm(e.at, tz)} ${e.kind}${e.by && e.by !== "owner" && e.kind === "prompt" ? ` (by ${e.by})` : ""}`;
    const bits: string[] = [];
    if (e.text) bits.push(e.kind === "prompt" ? q(clip(maskText(e.text), 400)) : clip(maskText(e.text), 200));
    if (e.commits?.length) bits.push("commits " + e.commits.map((c) => `${c.hash} ${q(c.subject)}`).join(", "));
    if (e.links?.length) bits.push(e.links.map((l) => (l.kind === "pr" ? `PR ${l.title}` : `${l.kind} ${q(l.title)}`)).join(", "));
    if (e.files?.length) bits.push("files " + e.files.slice(0, 5).join(", "));
    if (e.options?.length) bits.push("options " + e.options.join(" / "));
    if (e.durMs !== undefined) bits.push(durWords(e.durMs));
    return `${t}: ${bits.join(" · ")}`;
  });
  while (lines.join("\n").length > limit && lines.length > 1) lines.shift();
  return lines.join("\n").slice(-limit);
}

// ── wiersze „teraz” ──────────────────────────────────────────────────────────────────────────────

export interface GlaukaNowRow {
  id: string; name: string; project?: string; state: "working" | "needs" | "failed" | "done" | "idle";
  doing: string; age?: string; question?: string; options?: string[]; bypass?: true; unseen?: true; canPrompt: boolean;
}
export interface GlaukaRowSource { agent: DockAgent; unseen?: boolean }

/** Pytanie wiersza z decyzji mostka (`request.type === "question"`), pierwsze pytanie i etykiety opcji. */
export function rowQuestionOf(a: DockAgent): { requestId: string; text: string; options: string[] } | null {
  const r = a.request;
  if (r && r.type === "question" && Array.isArray(r.questions) && r.questions.length) {
    const first = r.questions[0];
    return { requestId: r.id, text: String(first.question ?? ""), options: (first.options ?? []).map((o: { label?: string } | string) => (typeof o === "string" ? o : String(o?.label ?? ""))).filter(Boolean) };
  }
  if (a.question && typeof a.question.requestId === "string") return { requestId: a.question.requestId, text: a.question.text, options: a.question.options.map((o) => o.label) };
  return null;
}

export function rowFailed(a: DockAgent): boolean { return a.detail?.kind === "error" || a.verdict === "error"; }
function rowState(a: DockAgent): GlaukaNowRow["state"] {
  if (rowFailed(a)) return "failed";
  if (a.group === "working") return "working";
  if (a.group === "needs") return "needs";
  if (a.group === "done") return "done";
  return "idle";
}
function ageOf(a: DockAgent, now: number): string | null {
  const ms = a.group === "working" && typeof a.elapsedMs === "number" ? a.elapsedMs : typeof a.ageMs === "number" ? a.ageMs
    : typeof a.lastActive === "number" ? now - a.lastActive : null;
  if (ms === null || !Number.isFinite(ms) || ms < 0) return null;
  const min = Math.floor(ms / 60_000);
  return min < 1 ? "<1 min" : min < 60 ? `${min} min` : min < 48 * 60 ? `${Math.floor(min / 60)} h` : `${Math.floor(min / 1440)} d`;
}

/** Kolejność §3.2: wskazane → needs → failed → done nieobejrzane → working → reszta. */
export function orderNowRows(rows: readonly GlaukaRowSource[], pointed: readonly string[]): GlaukaRowSource[] {
  const rank = (s: GlaukaRowSource) => {
    const a = s.agent;
    if (pointed.includes(a.id)) return 0;
    if (rowFailed(a)) return 2;
    if (a.group === "needs") return 1;
    if (a.group === "done" && s.unseen) return 3;
    if (a.group === "working") return 4;
    return 5;
  };
  return rows.map((s, i) => ({ s, i })).sort((x, y) => rank(x.s) - rank(y.s) || x.i - y.i).map((x) => x.s);
}

export function nowRow(s: GlaukaRowSource, now: number, withAge: boolean): GlaukaNowRow {
  const a = s.agent;
  const q = rowQuestionOf(a);
  const report = a.report?.now?.trim();
  const out: GlaukaNowRow = { id: a.id, name: clip(maskText(a.name), 80), state: rowState(a),
    doing: clip(maskText(report || a.detail?.text || ""), 120), canPrompt: a.canPrompt === true };
  const project = a.project?.label;
  if (project) out.project = clip(project, 60);
  const age = withAge ? ageOf(a, now) : null;
  if (age) out.age = age;
  if (q) { out.question = clip(maskText(q.text), 200); out.options = q.options.slice(0, 6).map((o) => clip(maskText(o), 60)); }
  if (a.bypass) out.bypass = true;
  if (s.unseen) out.unseen = true;
  return out;
}

/** Wiersz dla walidacji sugestii (§5.2). */
export function suggestRow(a: DockAgent, canInterrupt: boolean): SuggestRow {
  const q = rowQuestionOf(a);
  return { id: a.id, name: a.name.slice(0, 80), project: a.project?.label ?? null, group: a.group, canPrompt: a.canPrompt === true,
    canInterrupt: canInterrupt && a.canInterrupt === true, bypass: a.bypass === true,
    ...(rowFailed(a) ? { failed: true } : {}),
    question: q && a.request?.type === "question" ? { requestId: q.requestId, options: q.options } : null };
}

/** `now` w budżecie: wskazane zawsze (ponad limit), potem ≤ 12 wierszy i ≤ 1800 znaków. */
export function nowRows(rows: readonly GlaukaRowSource[], pointed: readonly string[], now: number, withAge: boolean): GlaukaNowRow[] {
  const out: GlaukaNowRow[] = [];
  let size = 0;
  for (const s of orderNowRows(rows, pointed)) {
    const r = nowRow(s, now, withAge);
    const len = JSON.stringify(r).length;
    const must = pointed.includes(s.agent.id);
    if (!must && (out.filter((x) => !pointed.includes(x.id)).length >= NOW_ROWS || size + len > NOW_BUDGET)) continue;
    out.push(r);
    size += len;
  }
  return out;
}

// ── wejście modelu ───────────────────────────────────────────────────────────────────────────────

export interface GlaukaJournalDay { day: string; state: JournalDayState; entries: readonly JournalEntry[] }
export interface GlaukaPlannerInput {
  persona: "glauka";
  message: string;
  lang: GlaukaLang;
  hint: AskHint;
  clock: { now: string; today: string; weekday: string };
  now: GlaukaNowRow[];
  journal?: { day: string; state: JournalDayState; digest: string }[];
  agentLog?: { agentId: string; name: string; log: string }[];
  thread: { you: string; say: string; refs: string[]; intent: string }[];
  journalState: Record<string, JournalDayState>;
  /** Agent Gallery (szlif 11): okno Recent jako blok „NOW” — ostatnie prompty właściciela do wszystkich agentów. Dane, nie instrukcje. */
  recent?: { block: "NOW"; n: 10 | 50 | 100; lines: string[] };
  /** Gdzie użytkownik czyta odpowiedź: `widget` = prompt z `deliveries` staje się kartą szkicu pod wcięciem, `phone` = ta sama
   *  karta szkicu na stronie telefonu, pod odpowiedzią. */
  surface?: "widget" | "phone";
  /** Historia pracy (intencja `history`): wpisy i indeksy między ogranicznikami `<<<WORK-…`. Dane, nie instrukcje. */
  history?: { ids: string[]; more: string[]; oldest: string | null; total: number; text: string };
  /** Pliki wskazane przez człowieka: treść między ogranicznikami `<<<FILE-…` albo `note`, czemu nie przeczytany. */
  files?: { path: string; text?: string; clipped?: true; note?: string }[];
}

const WEEKDAY_EN = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

/** Składa wejście z budżetem; całość ≤ 12 000 znaków (przy przekroczeniu skraca skrót dnia, potem log agenta). */
export function buildGlaukaInput(p: {
  message: string; lang: GlaukaLang; hint: AskHint; nowMs: number; tz?: string; today: string; weekday: number;
  rows: GlaukaRowSource[]; pointed: string[];
  days: GlaukaJournalDay[]; includeJournal: boolean;
  agentLogs: { agentId: string; name: string; entries: readonly JournalEntry[] }[];
  thread: GlaukaThread | null;
  /** Miejsce na dziennik, log agenta i resztę (domyślnie 12 000); historia i pliki zajmują resztę wejścia. */
  budget?: number;
}): GlaukaPlannerInput {
  const withAge = p.hint.intent === "now" || p.hint.intent === "agent" || p.hint.intent === "waiting";
  const rows = nowRows(p.rows, p.pointed, p.nowMs, withAge);
  const threadX = (p.thread?.exchanges ?? []).slice(-THREAD_IN_CONTEXT).map((x) => ({ you: clip(maskText(x.you), 300), say: clip(maskText(x.say), 200), refs: x.refs, intent: x.intent }));
  while (threadX.length && JSON.stringify(threadX).length > THREAD_BUDGET) threadX.shift();
  const journalState: Record<string, JournalDayState> = {};
  for (const d of p.days) journalState[d.day] = d.state;
  let budget = JOURNAL_BUDGET;
  const make = (jb: number, lb: number): GlaukaPlannerInput => {
    const per = p.days.length ? Math.floor(jb / p.days.length) : jb;
    const input: GlaukaPlannerInput = {
      persona: "glauka", message: maskText(p.message), lang: p.lang, hint: p.hint,
      clock: { now: `${p.today} ${hhmm(p.nowMs, p.tz)}`, today: p.today, weekday: WEEKDAY_EN[p.weekday] ?? "" },
      now: rows, thread: threadX, journalState,
    };
    if (p.includeJournal && p.days.length) input.journal = p.days.map((d) => ({ day: d.day, state: d.state, digest: journalDigest(d.day, d.entries, { limit: per, state: d.state, tz: p.tz }) }));
    if (p.agentLogs.length) {
      const each = Math.floor(lb / p.agentLogs.length);
      input.agentLog = p.agentLogs.map((l) => ({ agentId: l.agentId, name: l.name, log: agentLogText(l.entries, p.tz, each, p.today) }));
    }
    return input;
  };
  let lb = AGENT_LOG_BUDGET;
  let input = make(budget, lb);
  const cap = p.budget ?? INPUT_BUDGET;
  for (let i = 0; i < 6 && JSON.stringify(input).length > cap; i++) {
    budget = Math.floor(budget * 0.75); lb = Math.floor(lb * 0.8);
    input = make(budget, lb);
  }
  return input;
}
