/** WP-REMOTE (plan §8.3): widok odchudzony dla telefonu, liczony w procesie z ciała GET /api/agents (`local.agents()`).
 *
 *  Wiersz wchodzi, gdy: nie `closed`, nie `empty`, nie zwykła powłoka ani pusty terminal hosta (`isMineRow`) ORAZ
 *  (nie agent w tle ALBO agent w tle czeka na właściciela). Reszta żywych wierszy liczy się w `counts.hidden`.
 *  Kolejność: needs (najdłużej czekający) → working (najświeższy) → done → idle. `line` ≤ 200 znaków bez znaków
 *  sterujących i bez ścieżek katalogów. `rev` = 12 hex z SHA-1 widoku bez `now`, `elapsedMs` i `rev`.
 *  Treść pytań idzie tylko do zalogowanego telefonu (odpowiedź koperty), nigdy do logu ani audytu. */
import { createHash } from "node:crypto";
import type { DockAgent } from "../core/dock-server";
import type { DockRequest } from "../core/control-bridge";
import { isMineRow, rowPermission } from "../core/mine";
import type { InputReason, InputStatus } from "../input-service";
import { maskSecrets, maskText } from "./secret-mask";
import { hasHiddenChars, stripHiddenChars } from "../core/hidden-chars";
import type { PhonePerson } from "./people";

export type SlimGroup = "needs" | "working" | "done" | "idle";
export type SlimAsk = "question" | "permission" | "plan" | "codex" | "terminal";
export type QueueState = "queued" | "sending" | "sent" | "failed" | "canceled" | "expired";

export interface SlimQueueItem {
  id: string; agentId: string; preview: string; chars: number; createdAt: number;
  state: QueueState; reason: string | null; mine: boolean;
}

export interface SlimAgent {
  id: string; name: string; group: SlimGroup; provider: "claude" | "codex" | null; where: string; project: string | null;
  line: string; at: number | null; elapsedMs: number | null; progress: { done: number; total: number } | null;
  ask: SlimAsk | null; requestId: string | null; prompt: "now" | "queue" | "no"; promptReason: string | null;
  canInterrupt: boolean; queued: number; followed: boolean;
  /** Telefon K1: wiersz w pasie widgetu przy wcięciu (`main`), w szufladzie „Recent” (`recent`) albo poza widgetem. */
  strip?: "main" | "recent" | null;
  /** Telefon, etap I: Close dostępny (Claude z sesją, nie w tle, bez zaplanowanego zamknięcia). */
  canClose?: boolean;
  /** Telefon, etap I: Hide dostępny (sesja, `done`/`idle`, nieśledzony, nieschowany). */
  canHide?: boolean;
  /** Telefon, etap I: schowany gestem („×” na Macu albo Hide na telefonie). */
  tidied?: boolean;
}

export interface SlimState {
  v: 1; rev: string; now: number; mac: { id: string; name: string };
  counts: { needs: number; working: number; done: number; idle: number; hidden: number };
  agents: SlimAgent[]; queue: SlimQueueItem[];
  /** Telefon K1: liczba zakończonych sesji, które zwróciłoby `history.get`. */
  history?: { count: number };
  /** Prośby od osób czekające na tym Macu (jedna pozycja na osobę); brak pola = nic nie czeka. Bez treści prośby:
   *  strona mówi tylko „<imię> asks …” i „Answer on your Mac”. */
  people?: PhonePerson[];
  /** Glauka na telefonie: rozmowa działa (`talk`) i odcisk widocznego szkicu (zmiana = nowy `rev`, telefon dociąga szkic). */
  glauka?: SlimGlauka;
}

export interface SlimGlauka { talk: boolean; draft: { id: string; rev: number; sig: string } | null }

export const LINE_MAX = 200;
export const FEED_MAX_ITEMS = 12;
export const FEED_TEXT_MAX = 400;
/** Maks. długość promptu z telefonu (§8.5) i z Terminal.app (`TERMINAL_APP_MAX_CHARS`). */
export const PROMPT_MAX = 4000;
export const TERMINAL_APP_PROMPT_MAX = 200;

/** Powody InputService, przy których prompt czeka w kolejce (§8.5, tabela). Każdy inny = trwały. */
export const TRANSIENT_REASONS: ReadonlySet<string> = new Set<InputReason>(["not-idle", "pending", "unstable", "busy", "rate-limited", "stale-cli", "not-ready", "draft"]);
export const isTransient = (reason: string | null | undefined): boolean => !!reason && TRANSIENT_REASONS.has(reason);

// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069]+/g;
/** Ścieżka absolutna albo od katalogu domowego (co najmniej jeden `/` po korzeniu) → sama nazwa ostatniego elementu. */
const PATH = /(?:~|\/(?:Users|home|private|tmp|var|opt|Volumes|Applications|Library|etc|usr))(?:\/[^\s/"'`]+)+\/?/g;
const GENERIC_PATH = /(?:^|(?<=[\s("'`=:]))\/(?:[^\s/"'`]+\/)+[^\s/"'`]*/g;

/** Tekst do jednej linii: bez znaków sterujących, ścieżki → nazwa ostatniego elementu (chyba że `keepPaths`),
 *  białe znaki zwinięte, ≤ max. */
export function cleanLine(raw: unknown, max = LINE_MAX, keepPaths = false): string {
  if (typeof raw !== "string" || !raw) return "";
  let t = stripHiddenChars(raw.replace(CONTROL, " "));
  const base = (m: string) => m.replace(/\/+$/, "").split("/").filter(Boolean).pop() ?? "";
  if (!keepPaths) t = t.replace(PATH, base).replace(GENERIC_PATH, base);
  t = t.replace(/\s+/g, " ").trim();
  return [...t].length > max ? [...t].slice(0, max - 1).join("") + "…" : t;
}

/** Tekst wielowierszowy (polecenie zgody, feed): bez znaków sterujących i niewidocznych poza \n i \t, ≤ max. */
export function cleanText(raw: unknown, max: number): string {
  if (typeof raw !== "string") return "";
  // eslint-disable-next-line no-control-regex
  const t = stripHiddenChars(raw.replace(/\r\n?/g, "\n")).replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069]/g, "");
  return [...t].length > max ? [...t].slice(0, max - 1).join("") + "…" : t;
}

/** Telefon K1 (§1.1): każde pole tekstowe wychodzące na telefon — najpierw maskowanie, potem czyszczenie i obcięcie
 *  (maskowanie przed obcięciem, żeby ucięty sekret nie uciekł regułom). */
export const maskLine = (raw: unknown, max = LINE_MAX): string => cleanLine(typeof raw === "string" ? maskText(raw) : raw, max);
export const maskBlock = (raw: unknown, max: number): string => cleanText(typeof raw === "string" ? maskText(raw) : raw, max);

/** Wiersz widoczny na telefonie. */
export function visibleRow(a: DockAgent): boolean {
  if (!isMineRow(a)) return false;
  if (a.group !== "needs" && a.group !== "working" && a.group !== "done" && a.group !== "idle") return false;
  return a.kind !== "background" || a.group === "needs";
}

function askOf(a: DockAgent): SlimAsk | null {
  const r = a.request;
  if (r?.type === "question") return "question";
  if (r?.type === "permission") return "permission";
  if (r?.type === "plan") return "plan";
  if (typeof a.pendingCodexAction === "number" && a.pendingCodexAction > 0) return "codex";
  return a.group === "needs" ? "terminal" : null;
}

function lineOf(a: DockAgent, ask: SlimAsk | null): string {
  const r = a.request;
  if (ask === "question" && r?.questions?.length) return maskLine(r.questions[0].question);
  if (ask === "permission" && r) return maskLine(r.description || `${r.tool}: ${firstLine(rowPermission(r)?.command ?? r.summary)}`);
  if (ask === "plan") return "Plan ready for review";
  if (a.group === "working" && a.tasks?.current) return maskLine(a.tasks.current);
  // Pracujący bez bieżącego zadania: tylko świeży opis „doing”; raport końca poprzedniej tury (report.now) i opis
  // „done” są nieaktualne, gdy agent znów pracuje (szlif 15).
  if (a.group === "working") return maskLine(a.detail?.kind === "doing" ? a.detail.text : "") || "Working…";
  return maskLine(a.detail?.text || a.report?.now || "");
}

const firstLine = (s: string) => s.split("\n")[0] ?? "";

function atOf(a: DockAgent, now: number): number | null {
  if (typeof a.lastActive === "number" && a.group !== "needs") return a.lastActive;
  // Zaokrąglenie do sekundy: `now - ageMs` drga o milisekundy między odczytami, a `at` wchodzi do `rev`.
  if (typeof a.ageMs === "number") return Math.floor((now - a.ageMs) / 1000) * 1000;
  return typeof a.lastActive === "number" ? a.lastActive : null;
}

function promptOf(ask: SlimAsk | null, status: InputStatus | null): { prompt: SlimAgent["prompt"]; promptReason: string | null } {
  // Otwarte pytanie albo zgoda: telefon odpowiada kartą (`answer` / `permission`), prompt = 409 pending-question.
  if (ask === "question" || ask === "permission") return { prompt: "no", promptReason: "pending" };
  if (!status) return { prompt: "no", promptReason: "unknown-target" };
  if (status.ready) return { prompt: "now", promptReason: null };
  const reason = status.reason ?? "error";
  return isTransient(reason) ? { prompt: "queue", promptReason: reason } : { prompt: "no", promptReason: reason };
}

const RANK: Record<SlimGroup, number> = { needs: 0, working: 1, done: 2, idle: 3 };

/** Porządek telefonu: needs (najdłużej czekający pierwszy), potem working, done, idle (najświeższy pierwszy); remis: id. */
export function slimCompare(a: SlimAgent, b: SlimAgent): number {
  if (a.group !== b.group) return RANK[a.group] - RANK[b.group];
  const ta = a.at ?? 0, tb = b.at ?? 0;
  if (ta !== tb) return a.group === "needs" ? ta - tb : tb - ta;
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
}

export interface SlimInput {
  body: { now: number; agents: DockAgent[]; mine?: unknown };
  /** Telefon K1: liczba sesji w historii (`history.count`); brak = 0. */
  historyCount?: number;
  mac: { id: string; name: string };
  queue: readonly (Omit<SlimQueueItem, "mine"> & { deviceId: string })[];
  deviceId: string;
  inputStatus: (id: string) => InputStatus | null;
  /** Telefon, etap I: wiersze schowane i w trakcie zamykania (`RemoteCoreApi.closeInfo`); brak = puste. */
  closeInfo?: { tidied: ReadonlySet<string>; closing: ReadonlySet<string> } | null;
  /** Prośby od osób już przefiltrowane (`phonePeople`); puste = pole `people` nie wchodzi do widoku. */
  people?: readonly PhonePerson[];
  /** Glauka na telefonie (`glaukaState`); brak = pole `glauka` nie wchodzi do widoku. */
  glauka?: SlimGlauka | null;
}

/** Telefon, etap I (§7): flagi akcji wiersza. */
export function closeFlags(a: DockAgent, info: SlimInput["closeInfo"]): { canClose: boolean; canHide: boolean; tidied: boolean } {
  const tidied = !!info?.tidied.has(a.id);
  const followed = a.followed === true || a.watched === true;
  const canClose = a.provider !== "codex" && !!a.sessionId && !info?.closing.has(a.id) && a.kind !== "background";
  const canHide = !!a.sessionId && (a.group === "done" || a.group === "idle") && !followed && !tidied && a.kind !== "background";
  return { canClose, canHide, tidied };
}

export function slimRow(a: DockAgent, now: number, status: InputStatus | null, queued: number, strip: "main" | "recent" | null = null): SlimAgent {
  const ask = askOf(a);
  const r = a.request;
  const requestId = r && (ask === "question" || ask === "permission" || ask === "plan") ? r.id : null;
  const group = a.group as SlimGroup;
  return {
    id: a.id, name: maskLine(a.name, 60) || "Agent", group, provider: a.provider ?? null,
    where: maskLine((a.where ?? "").split(" · ")[0], 40), project: a.project?.label ? maskLine(a.project.label, 60) : null,
    line: lineOf(a, ask), at: atOf(a, now), elapsedMs: group === "working" && typeof a.elapsedMs === "number" ? a.elapsedMs : null,
    progress: a.tasks && a.tasks.total > 0 ? { done: a.tasks.done, total: a.tasks.total } : null,
    ask, requestId, ...promptOf(ask, status),
    canInterrupt: a.canInterrupt === true && group === "working", queued, followed: a.followed === true || a.watched === true,
    strip,
  };
}

/** Widok `state` (§8.3). */
export function buildSlimState(inp: SlimInput): SlimState {
  const now = inp.body.now;
  const queue: SlimQueueItem[] = inp.queue.map(({ deviceId, ...q }) => ({ ...q, preview: maskLine(q.preview, LINE_MAX), mine: deviceId === inp.deviceId }));
  const strips = stripsOf(inp.body.mine);
  const active = new Map<string, number>();
  for (const q of queue) if (q.state === "queued" || q.state === "sending") active.set(q.agentId, (active.get(q.agentId) ?? 0) + 1);
  const agents: SlimAgent[] = [];
  let hidden = 0;
  for (const a of inp.body.agents) {
    if (visibleRow(a)) agents.push({ ...slimRow(a, now, safeStatus(inp.inputStatus, a.id), active.get(a.id) ?? 0, strips.get(a.id) ?? null),
      ...(inp.closeInfo !== undefined ? closeFlags(a, inp.closeInfo) : {}) });
    else if (!a.closed && !a.empty) hidden++;
  }
  agents.sort(slimCompare);
  const counts = { needs: 0, working: 0, done: 0, idle: 0, hidden };
  // Schowany (etap I) nie liczy się w grupach: telefon pokazuje go tylko w „Hidden · N”.
  for (const a of agents) if (!a.tidied) counts[a.group]++;
  const history = { count: Math.max(0, Math.floor(inp.historyCount ?? 0)) };
  const people = inp.people?.length ? inp.people.map((p) => ({ ...p })) : null;
  const glauka = inp.glauka ? { talk: inp.glauka.talk === true, draft: inp.glauka.draft ? { ...inp.glauka.draft } : null } : null;
  const view = { v: 1 as const, mac: { id: inp.mac.id, name: maskLine(inp.mac.name, 60) }, counts, agents, queue, history, ...(people ? { people } : {}), ...(glauka ? { glauka } : {}) };
  return { v: 1, rev: revOf(view), now, mac: view.mac, counts, agents, queue, history, ...(people ? { people } : {}), ...(glauka ? { glauka } : {}) };
}

/** `mine.visible` → `main`, `mine.others` → `recent` (kontrakt §2.1); zły kształt = pusta mapa. */
function stripsOf(mine: unknown): Map<string, "main" | "recent"> {
  const m = new Map<string, "main" | "recent">();
  if (!mine || typeof mine !== "object") return m;
  const o = mine as { visible?: unknown; others?: unknown };
  if (Array.isArray(o.others)) for (const id of o.others) if (typeof id === "string") m.set(id, "recent");
  if (Array.isArray(o.visible)) for (const id of o.visible) if (typeof id === "string") m.set(id, "main");
  return m;
}

function safeStatus(get: (id: string) => InputStatus | null, id: string): InputStatus | null {
  try { return get(id); } catch { return null; }
}

/** `rev`: SHA-1 (12 hex) widoku bez `now`, `elapsedMs` i `rev` — sam upływ czasu nie zmienia rewizji. */
export function revOf(view: { agents: SlimAgent[] } & Record<string, unknown>): string {
  const stable = { ...view, now: undefined, rev: undefined, agents: view.agents.map((a) => ({ ...a, elapsedMs: undefined })) };
  return createHash("sha1").update(JSON.stringify(stable)).digest("hex").slice(0, 12);
}

// ── agent.get ──

export interface SlimAgentDetail extends SlimAgent {
  model: string; branch: string | null;
  feed: { at: number; text: string }[];
  question: { requestId: string; parts: { text: string; header?: string; options: { label: string; description?: string }[]; multi: boolean }[] } | null;
  permission: { requestId: string; tool: string; description?: string; command: string; truncated?: true; masked?: true; diff?: { file: string; added: number; removed: number } } | null;
  input: { ready: boolean; reason: string | null; maxChars: number; multiline: boolean };
  queue: SlimQueueItem[];
}

type SlimOption = { label: string; description?: string };
const optionKey = (o: SlimOption) => `${o.label}\u0000${o.description ?? ""}`;
const hasDuplicates = (opts: readonly SlimOption[]) => new Set(opts.map(optionKey)).size !== opts.length;

/** Opcje pytania na telefon. Telefon odpowiada indeksem opcji, więc dwie różne opcje nie mogą wyglądać tak samo:
 *  gdy skrócenie ścieżek zrównało etykiety, wracają pełne (po masce); gdy nadal się powtarzają (np. dwa różne
 *  sekrety pod tą samą maską albo obcięcie), etykieta dostaje numer opcji. */
export function optionsOf(raw: readonly { label: string; description?: string }[]): SlimOption[] {
  const build = (keepPaths: boolean): SlimOption[] => raw.map((o) => {
    const label = cleanLine(typeof o.label === "string" ? maskText(o.label) : o.label, 200, keepPaths);
    return o.description ? { label, description: maskBlock(o.description, 600) } : { label };
  });
  let opts = build(false);
  if (!hasDuplicates(opts)) return opts;
  opts = build(true);
  if (!hasDuplicates(opts)) return opts;
  const counts = new Map<string, number>();
  for (const o of opts) counts.set(optionKey(o), (counts.get(optionKey(o)) ?? 0) + 1);
  return opts.map((o, i) => counts.get(optionKey(o))! > 1 ? { ...o, label: `${[...o.label].slice(0, 190).join("")} (option ${i + 1})` } : o);
}

function questionOf(r: DockRequest | null | undefined): SlimAgentDetail["question"] {
  if (!r || r.type !== "question" || !r.questions?.length) return null;
  return {
    requestId: r.id,
    parts: r.questions.map((q) => ({
      text: maskBlock(q.question, 2000), ...(q.header ? { header: maskLine(q.header, 60) } : {}),
      options: optionsOf(q.options),
      multi: q.multiSelect === true,
    })),
  };
}

function permissionOf(r: DockRequest | null | undefined): SlimAgentDetail["permission"] {
  const p = rowPermission(r);
  if (!p) return null;
  // Polecenie do zatwierdzenia: tylko reguły silne (pełny skrót commita ma być widoczny); trafienie = `masked`.
  const cmd = maskSecrets(p.command, { weak: false });
  const desc = p.description ? maskSecrets(p.description, { weak: false }) : null;
  // Znaki niewidoczne w poleceniu albo opisie: telefon pokazałby inną treść niż ta, na którą zgoda się zgadza.
  const masked = cmd.strong > 0 || (desc?.strong ?? 0) > 0 || hasHiddenChars(p.command) || (!!p.description && hasHiddenChars(p.description));
  return { requestId: p.requestId, tool: maskLine(p.tool, 60), ...(desc ? { description: cleanLine(desc.text, 200) } : {}),
    command: cleanText(cmd.text, 8000), ...(p.truncated ? { truncated: true as const } : {}), ...(masked ? { masked: true as const } : {}),
    ...(p.diff ? { diff: { file: cleanLine(p.diff.file, 120), added: p.diff.added, removed: p.diff.removed } } : {}) };
}

/** Szczegół agenta (`agent.get`, §8.3). null = nieznany albo ukryty wiersz. */
export function buildAgentDetail(a: DockAgent, now: number, status: InputStatus | null, queue: SlimQueueItem[]): SlimAgentDetail {
  const mineQ = queue.filter((q) => q.agentId === a.id).map((q) => ({ ...q, preview: maskLine(q.preview, LINE_MAX) }));
  const base = slimRow(a, now, status, mineQ.filter((q) => q.state === "queued" || q.state === "sending").length);
  const terminalApp = status?.target === "terminal-app";
  const feed = (a.feed ?? []).slice(-FEED_MAX_ITEMS).map((f) => ({ at: f.at, text: maskBlock(f.text, FEED_TEXT_MAX) }));
  return {
    ...base, model: maskLine(a.model ?? "", 40), branch: a.branch ? maskLine(a.branch, 80) : null, feed,
    question: questionOf(a.request), permission: permissionOf(a.request),
    input: { ready: status?.ready === true && base.prompt === "now", reason: base.promptReason,
      maxChars: terminalApp ? TERMINAL_APP_PROMPT_MAX : PROMPT_MAX, multiline: !terminalApp },
    queue: mineQ,
  };
}
