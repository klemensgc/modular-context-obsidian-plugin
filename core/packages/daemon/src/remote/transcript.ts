/** Telefon, krok 1 (kontrakt §3.2–§3.7): rekordy pliku sesji Claude Code → elementy rozmowy dla telefonu.
 *
 *  Elementy: `user` (prompt właściciela), `agent` (bloki `text` odpowiedzi), `tools` (kroki narzędzi w jednej linii,
 *  wynik po stuknięciu przez `ref`), `note` (kompakcja, przerwanie, polecenie `/…`, błąd API). Pomijane zawsze:
 *  myślenie, obrazy (zostaje liczba), treść wyników narzędzi, załączniki, podagenci, wstrzyknięte instrukcje.
 *  Każdy tekst przechodzi przez `maskText` przed obcięciem; nic z treści nie trafia do logu.
 *
 *  Strona od końca: najwyżej `limit` (≤ 20) wiadomości `user` + `agent`, ≤ 120 kroków, ciało ≤ 48 KB. */
import { cleanLine, cleanText } from "./slim";
import { maskSecrets, maskText, MASK_INPUT_MAX } from "./secret-mask";
import { newBudget, TranscriptFile, type Budget, type Line } from "./transcript-reader";

export const PAGE_LIMIT_MAX = 20;
export const PAGE_BYTES_MAX = 48 * 1024;
/** Zapas na `session`, kursory i pola strony. */
const ITEMS_BYTES_MAX = PAGE_BYTES_MAX - 2 * 1024;
export const TEXT_MAX = 6000;
export const STEPS_PER_ITEM = 30;
export const STEPS_PER_PAGE = 120;
export const LABEL_MAX = 90;
export const NOTE_MAX = 200;
export const TOOL_TEXT_MAX = 16 * 1024;
const TOOL_HEAD = 12 * 1024;
const TOOL_TAIL = 4 * 1024;
export const ITEM_TEXT_MAX = 48 * 1024;
export const TOOL_USE_ID_RE = /^[A-Za-z0-9_-]{1,80}$/;

export type StepState = "ok" | "error" | "running";
export interface Step { ref?: string; label: string; state: StepState; at: number }
export type Item =
  | { t: "user"; id: string; at: number; text: string; cut?: number; images?: number }
  | { t: "agent"; id: string; at: number; text: string; cut?: number }
  | { t: "tools"; id: string; at: number; n: number; steps: Step[] }
  | { t: "note"; id: string; at: number; kind: "compacted" | "interrupted" | "command" | "api-error"; text: string };

// ── Rekord → zdarzenia ──

export type Ev =
  | { t: "user"; text: string; images: number }
  | { t: "agent"; mid: string | null; text: string }
  | { t: "tool"; tid: string; name: string; label: string }
  | { t: "result"; tid: string; error: boolean }
  | { t: "note"; kind: "compacted" | "interrupted" | "command" | "api-error"; text: string }
  | { t: "hidden" };

const INJECTED = ["<system-reminder>", "<local-command-", "<command-message>", "<task-notification>", "<bash-input>", "<bash-stdout>", "<bash-stderr>",
  "Caveat:", "Base directory for this skill:"];
const SKIP_TYPES = new Set(["attachment", "api-request", "api-request-blob", "api-request-shape", "mode", "permission-mode", "queue-operation",
  "last-prompt", "ai-title", "agent-name", "cost-state", "tools-used", "session-owner", "atis-latch", "summary"]);

/** Szybki filtr bajtowy: tylko te linie trafiają do JSON.parse. */
export function candidate(b: Buffer): boolean {
  return b.includes('"type":"user"') || b.includes('"type":"assistant"') || b.includes('"compact_boundary"') || b.includes('"queued_command"');
}

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const str = (v: unknown) => (typeof v === "string" ? v : "");

function blocks(content: unknown): Record<string, unknown>[] {
  if (typeof content === "string") return [{ type: "text", text: content }];
  return Array.isArray(content) ? content.filter(isObj) : [];
}

function promptText(raw: string): { text: string; images: number } {
  let t = raw.replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, "");
  let images = 0;
  t = t.replace(/\[Image #\d{1,4}\]/g, () => { images++; return ""; });
  return { text: t.trim(), images };
}

function commandNote(text: string): string {
  const name = /<command-name>([\s\S]{0,200}?)<\/command-name>/.exec(text)?.[1]?.trim() ?? "";
  const args = /<command-args>([\s\S]{0,400}?)<\/command-args>/.exec(text)?.[1]?.trim() ?? "";
  return [name.startsWith("/") ? name : name ? `/${name}` : "", args].filter(Boolean).join(" ");
}

/** Zdarzenia z jednego rekordu (§3.4). Pusta lista = rekord bez znaczenia dla rozmowy. */
export function recordEvents(o: unknown): Ev[] {
  if (!isObj(o)) return [];
  const type = o.type;
  if (o.isSidechain === true) return type === "user" || type === "assistant" ? [{ t: "hidden" }] : [];
  if (type === "system") return o.subtype === "compact_boundary" ? [{ t: "note", kind: "compacted", text: "Earlier conversation was compacted here." }] : [];
  if (type === "attachment") {
    const a = o.attachment;
    if (!isObj(a) || a.type !== "queued_command") return [];
    const human = (isObj(a.origin) ? a.origin.kind === "human" : false) || a.humanTurn === true;
    if (a.commandMode === "prompt" && human && typeof a.prompt === "string") {
      const p = promptText(a.prompt);
      return p.text || p.images ? [{ t: "user", ...p }] : [];
    }
    return [{ t: "hidden" }];
  }
  if (typeof type === "string" && SKIP_TYPES.has(type)) return [];
  const msg = isObj(o.message) ? o.message : null;
  if (type === "user") {
    if (o.isMeta === true || o.isCompactSummary === true || o.isVisibleInTranscriptOnly === true) return [{ t: "hidden" }];
    const bs = blocks(msg?.content);
    const results = bs.filter((b) => b.type === "tool_result");
    if (results.length) {
      return results.filter((b) => typeof b.tool_use_id === "string" && TOOL_USE_ID_RE.test(b.tool_use_id))
        .map((b) => ({ t: "result" as const, tid: b.tool_use_id as string, error: b.is_error === true }));
    }
    const raw = bs.filter((b) => b.type === "text").map((b) => str(b.text)).join("\n");
    const imageBlocks = bs.filter((b) => b.type === "image").length;
    const lead = raw.trimStart();
    if (lead.startsWith("[Request interrupted by user")) return [{ t: "note", kind: "interrupted", text: "You stopped the turn." }];
    if (isObj(o.origin)) {
      if (o.origin.kind !== "human") return [{ t: "hidden" }];
    } else if (INJECTED.some((p) => lead.startsWith(p))) {
      return [{ t: "hidden" }];
    }
    if (lead.startsWith("<command-name>") || lead.includes("<command-name>")) {
      const n = commandNote(raw);
      return n ? [{ t: "note", kind: "command", text: n }] : [{ t: "hidden" }];
    }
    const p = promptText(raw);
    const images = Math.max(p.images, imageBlocks);
    return p.text || images ? [{ t: "user", text: p.text, images }] : [];
  }
  if (type === "assistant") {
    if (o.isApiErrorMessage === true) {
      const t = blocks(msg?.content).filter((b) => b.type === "text").map((b) => str(b.text)).join("\n");
      return [{ t: "note", kind: "api-error", text: t.split("\n")[0] ?? "" }];
    }
    if (msg?.model === "<synthetic>") return [];
    const mid = typeof msg?.id === "string" ? msg.id : null;
    const out: Ev[] = [];
    for (const b of blocks(msg?.content)) {
      if (b.type === "text") {
        const t = str(b.text);
        if (t.trim() && t.trim() !== "No response requested.") out.push({ t: "agent", mid, text: t });
      } else if (b.type === "tool_use" && typeof b.id === "string" && TOOL_USE_ID_RE.test(b.id)) {
        const name = str(b.name) || "Tool";
        out.push({ t: "tool", tid: b.id, name, label: toolLabel(name, isObj(b.input) ? b.input : {}) });
      }
    }
    return out;
  }
  return [];
}

const fileName = (p: unknown) => (typeof p === "string" ? p.split("/").filter(Boolean).pop() ?? "" : "");

/** Etykieta kroku po angielsku (§3.3), ≤ 90 znaków, ścieżki skrócone, po maskowaniu. */
export function toolLabel(name: string, input: Record<string, unknown>): string {
  let l: string;
  const s = (k: string) => str(input[k]);
  // Maskowanie przed doklejeniem `$ `: reguły zakotwiczone na początku wiersza (wpis netrc) muszą widzieć polecenie.
  if (name === "Bash") l = `$ ${maskText((s("description") || s("command").split("\n")[0]).slice(0, 4000))}`;
  else if (name === "Read" || name === "Edit" || name === "Write" || name === "MultiEdit" || name === "NotebookEdit") l = `${name === "MultiEdit" ? "Edit" : name === "NotebookEdit" ? "Edit" : name} ${fileName(s("file_path") || s("notebook_path"))}`;
  else if (name === "Grep" || name === "Glob") l = `${name} ${s("pattern")}`;
  else if (name === "WebFetch") l = `Fetch ${s("url").replace(/^https?:\/\//, "").split("?")[0]}`;
  else if (name === "WebSearch") l = `Search ${s("query")}`;
  else if (name === "Agent" || name === "Task") l = `Agent ${s("description")}`;
  else if (name === "Skill") l = `/${s("skill") || s("command")}`;
  else if (name === "AskUserQuestion") l = "Question for you";
  else if (name.startsWith("mcp__")) { const [, server = "", ...tool] = name.split("__"); l = `${server} · ${tool.join("__")}`; }
  else l = name;
  return cleanLine(maskText(l.slice(0, 4000)), LABEL_MAX) || name.slice(0, LABEL_MAX);
}

/** Tekst wiadomości: maskowanie przed obcięciem; `cut` = ile znaków zostało na Macu. */
export function messageText(raw: string, max = TEXT_MAX): { text: string; cut?: number; masked: number } {
  const m = maskSecrets(raw.length > MASK_INPUT_MAX ? raw.slice(0, MASK_INPUT_MAX) : raw);
  const clean = cleanText(m.text, Number.MAX_SAFE_INTEGER);
  const chars = [...clean];
  const rawLen = [...raw].length;
  if (chars.length <= max && raw.length <= MASK_INPUT_MAX) return { text: clean, masked: m.hits };
  const kept = chars.slice(0, max).join("");
  return { text: kept, cut: Math.max(1, rawLen - max), masked: m.hits };
}

const parseAt = (o: Record<string, unknown>): number => {
  const t = typeof o.timestamp === "string" ? Date.parse(o.timestamp) : NaN;
  return Number.isFinite(t) ? t : 0;
};

// ── Strona ──

interface LineEvs { start: number; end: number; at: number; evs: Ev[] }

export interface PageResult {
  items: Item[]; first: number; last: number; more: boolean; partial: boolean; hidden: number; masked: number; bytes: number;
}

function parseLine(l: Line): { at: number; evs: Ev[] } | "long" | null {
  if (!l.bytes) return "long";
  if (!l.bytes.length || !candidate(l.bytes)) return null;
  let o: unknown;
  try { o = JSON.parse(l.bytes.toString("utf8")); } catch { return null; }
  if (!isObj(o)) return null;
  return { at: parseAt(o), evs: recordEvents(o) };
}

/** Wiadomości w linii: prompt albo tekst nowej odpowiedzi. Tekst łączy się z sąsiednim tekstem tej samej odpowiedzi
 *  (`message.id`) tylko bez kroku ani notatki pomiędzy — tak samo jak w `assemble`. */
function msgCount(mid: { v: string | null | undefined }, l: LineEvs, backward: boolean): number {
  let n = 0;
  for (const e of backward ? [...l.evs].reverse() : l.evs) {
    if (e.t === "agent") { if (e.mid === null || e.mid !== mid.v) n++; mid.v = e.mid; }
    else if (e.t === "user") { n++; mid.v = undefined; }
    else if (e.t === "tool" || e.t === "note") mid.v = undefined;
  }
  return n;
}

const evBytes = (e: Ev): number => e.t === "user" || e.t === "agent" ? Math.min(Buffer.byteLength(JSON.stringify(e.text.slice(0, TEXT_MAX * 2))), TEXT_MAX * 6) + 90
  : e.t === "tool" ? Buffer.byteLength(JSON.stringify(e.label)) + 110 : e.t === "note" ? 300 : 0;
const evSteps = (e: Ev) => (e.t === "tool" ? 1 : 0);

/** Elementy z listy linii (chronologicznie); wyniki narzędzi rozwiązywane w obrębie listy i z `extra`. */
function assemble(lines: LineEvs[], extra: Map<string, { ref: string; error: boolean }>): { items: Item[]; masked: number } {
  const results = new Map(extra);
  for (const l of lines) for (const e of l.evs) if (e.t === "result") results.set(e.tid, { ref: `${l.start}:${e.tid}`, error: e.error });
  const items: Item[] = [];
  let masked = 0;
  let lastAgentMid: string | null | undefined;
  for (const l of lines) {
    let k = 0;
    const nextId = () => `o${l.start}${k++ ? `.${k - 1}` : ""}`;
    for (const e of l.evs) {
      const tail = items[items.length - 1];
      if (e.t === "user") {
        const m = messageText(e.text);
        masked += m.masked;
        items.push({ t: "user", id: nextId(), at: l.at, text: m.text, ...(m.cut ? { cut: m.cut } : {}), ...(e.images ? { images: e.images } : {}) });
        lastAgentMid = undefined;
      } else if (e.t === "agent") {
        const prev = [...items].reverse().find((i) => i.t === "agent" || i.t === "user");
        if (prev && prev.t === "agent" && e.mid !== null && e.mid === lastAgentMid && tail && (tail === prev)) {
          const m = messageText(`${prev.text}\n\n${e.text}`);
          masked += m.masked;
          prev.text = m.text;
          if (m.cut) prev.cut = m.cut;
        } else {
          const m = messageText(e.text);
          masked += m.masked;
          items.push({ t: "agent", id: nextId(), at: l.at, text: m.text, ...(m.cut ? { cut: m.cut } : {}) });
        }
        lastAgentMid = e.mid;
      } else if (e.t === "tool") {
        const r = results.get(e.tid);
        const step: Step = r ? { ref: r.ref, label: e.label, state: r.error ? "error" : "ok", at: l.at } : { label: e.label, state: "running", at: l.at };
        if (tail && tail.t === "tools" && tail.n < STEPS_PER_ITEM) { tail.steps.push(step); tail.n++; }
        else items.push({ t: "tools", id: nextId(), at: l.at, n: 1, steps: [step] });
      } else if (e.t === "note") {
        const text = e.kind === "compacted" || e.kind === "interrupted" ? e.text : cleanLine(maskText(e.text), NOTE_MAX);
        items.push({ t: "note", id: nextId(), at: l.at, kind: e.kind, text });
        lastAgentMid = undefined;
      }
    }
  }
  return { items, masked };
}

export interface PageOptions { before?: number; after?: number; limit: number; budget: Budget }

/** Jedna strona transkryptu (§3.2). Kursory jako offsety; wołający zamienia je na napisy. */
export async function readPage(file: TranscriptFile, o: PageOptions): Promise<PageResult> {
  const limit = Math.max(1, Math.min(PAGE_LIMIT_MAX, o.limit));
  const lines: LineEvs[] = [];
  let hidden = 0, bytes = 0, steps = 0, msgs = 0;
  let first: number, last: number, more: boolean;
  const mid = { v: undefined as string | null | undefined };
  const fits = (l: LineEvs, backward: boolean): boolean => {
    const save = mid.v;
    const n = msgCount(mid, l, backward);
    const b = l.evs.reduce((s, e) => s + evBytes(e), 0);
    const st = l.evs.reduce((s, e) => s + evSteps(e), 0);
    if (lines.length && (msgs + n > limit || bytes + b > ITEMS_BYTES_MAX || steps + st > STEPS_PER_PAGE)) { mid.v = save; return false; }
    msgs += n; bytes += b; steps += st;
    return true;
  };
  if (o.after === undefined) {
    const end = o.before ?? await file.lastComplete(o.budget);
    last = end;
    first = end;
    more = false;
    for await (const l of file.backward(end, o.budget)) {
      const p = parseLine(l);
      if (p === "long") { hidden++; first = l.start; continue; }
      if (!p) { first = l.start; continue; }
      const le: LineEvs = { start: l.start, end: l.end, at: p.at, evs: p.evs.filter((e) => e.t !== "hidden") };
      const h = p.evs.length - le.evs.length;
      if (!fits(le, true)) { more = true; break; }
      hidden += h;
      lines.unshift(le);
      first = l.start;
    }
    if (!more) more = first > 0;
  } else {
    first = o.after;
    last = o.after;
    more = o.after > 0;
    for await (const l of file.forward(o.after, o.budget)) {
      const p = parseLine(l);
      if (p === "long") { hidden++; last = l.end + 1; continue; }
      if (!p) { last = l.end + 1; continue; }
      const le: LineEvs = { start: l.start, end: l.end, at: p.at, evs: p.evs.filter((e) => e.t !== "hidden") };
      const h = p.evs.length - le.evs.length;
      if (!fits(le, false)) break;
      hidden += h;
      lines.push(le);
      last = l.end + 1;
    }
  }
  const partial = o.budget.exhausted && msgs < limit;
  // Krok bez wyniku na starszej stronie: wynik bywa tuż za granicą — krótki odczyt w przód (≤ 2 MiB).
  const extra = new Map<string, { ref: string; error: boolean }>();
  if (o.after === undefined && o.before !== undefined && o.before < file.size) {
    const open = new Set<string>();
    for (const l of lines) for (const e of l.evs) { if (e.t === "tool") open.add(e.tid); else if (e.t === "result") open.delete(e.tid); }
    if (open.size) {
      const peek = newBudget(o.budget.signal, 2 * 1024 * 1024, 200);
      for await (const l of file.forward(o.before, peek)) {
        const p = parseLine(l);
        if (p && p !== "long") for (const e of p.evs) if (e.t === "result" && open.has(e.tid)) { extra.set(e.tid, { ref: `${l.start}:${e.tid}`, error: e.error }); open.delete(e.tid); }
        if (!open.size) break;
      }
    }
  }
  const { items, masked } = assemble(lines, extra);
  // Twarda granica ciała: zbyt duża strona traci najstarsze elementy, `first` przesuwa się za nie.
  if (o.after === undefined) {
    while (items.length > 1 && Buffer.byteLength(JSON.stringify(items)) > ITEMS_BYTES_MAX) {
      items.shift();
      first = Number(/^o(\d+)/.exec(items[0].id)?.[1] ?? first);
      more = true;
    }
  }
  if (o.after !== undefined) {
    while (items.length > 1 && Buffer.byteLength(JSON.stringify(items)) > ITEMS_BYTES_MAX) {
      items.pop();
      const lastItem = items[items.length - 1];
      const lineStart = Number(/^o(\d+)/.exec(lastItem.id)?.[1] ?? first);
      const l = lines.find((x) => x.start === lineStart);
      last = l ? l.end + 1 : last;
    }
  }
  return { items, first, last, more, partial, hidden, masked, bytes: Buffer.byteLength(JSON.stringify(items)) };
}

// ── transcript.tool ──

export interface ToolOutput { tool: string; error: boolean; output: { text: string; lines: number; shown: number; images: number }; masked: number }

function resultText(content: unknown): { text: string; images: number } {
  if (typeof content === "string") return { text: content, images: 0 };
  let images = 0;
  const parts: string[] = [];
  for (const b of blocks(content)) {
    if (b.type === "text") parts.push(str(b.text));
    else if (b.type === "image") images++;
  }
  return { text: parts.join("\n"), images };
}

/** Pierwsze 12 KB i ostatnie 4 KB całymi liniami z jedną linią `…`; maskowanie przed i po cięciu. */
export function clipToolText(raw: string): { text: string; lines: number; shown: number; masked: number } {
  const total = raw === "" ? 0 : raw.split("\n").length;
  if (Buffer.byteLength(raw) <= TOOL_TEXT_MAX) {
    const m = maskSecrets(raw);
    let t = m.text;
    if (Buffer.byteLength(t) > TOOL_TEXT_MAX) t = Buffer.from(t).subarray(0, TOOL_TEXT_MAX).toString("utf8").replace(/�$/, "");
    return { text: t, lines: total, shown: t === "" ? 0 : t.split("\n").length, masked: m.hits };
  }
  // Zapas 2 KB z każdej strony, żeby sekret na granicy cięcia był rozpoznany w całości.
  const headRaw = raw.slice(0, TOOL_HEAD + 2048);
  const tailRaw = raw.slice(-(TOOL_TAIL + 2048));
  const mh = maskSecrets(headRaw), mt = maskSecrets(tailRaw);
  const head = byLines(mh.text, TOOL_HEAD, "head");
  const tail = byLines(mt.text, TOOL_TAIL, "tail");
  let text = `${head}\n…\n${tail}`;
  const again = maskSecrets(text);
  text = again.text;
  if (Buffer.byteLength(text) > TOOL_TEXT_MAX) text = Buffer.from(text).subarray(0, TOOL_TEXT_MAX).toString("utf8").replace(/�$/, "");
  return { text, lines: total, shown: text.split("\n").length, masked: mh.hits + mt.hits + again.hits };
}

function byLines(t: string, max: number, side: "head" | "tail"): string {
  if (Buffer.byteLength(t) <= max) return t;
  const ls = t.split("\n");
  const out: string[] = [];
  let n = 0;
  const seq = side === "head" ? ls : [...ls].reverse();
  for (const l of seq) {
    const b = Buffer.byteLength(l) + 1;
    if (n + b > max) break;
    out.push(l); n += b;
  }
  if (!out.length) {
    // Jedna linia dłuższa niż cały przydział: cięcie po znakach.
    const one = seq[0] ?? "";
    return side === "head" ? Buffer.from(one).subarray(0, max).toString("utf8").replace(/�$/, "") : Buffer.from(one).subarray(-max).toString("utf8").replace(/^�/, "");
  }
  return (side === "head" ? out : out.reverse()).join("\n");
}

/** Wynik jednego kroku spod `offset` (§3.5). null = nie ma takiego wyniku. */
export async function readToolResult(file: TranscriptFile, offset: number, tid: string, signal?: AbortSignal): Promise<ToolOutput | null> {
  const line = await file.lineAt(offset, newBudget(signal));
  if (!line?.bytes) return null;
  let o: unknown;
  try { o = JSON.parse(line.bytes.toString("utf8")); } catch { return null; }
  if (!isObj(o) || o.type !== "user" || o.isSidechain === true) return null;
  const b = blocks(isObj(o.message) ? o.message.content : null).find((x) => x.type === "tool_result" && x.tool_use_id === tid);
  if (!b) return null;
  const r = resultText(b.content);
  const clip = clipToolText(r.text);
  const name = await toolName(file, offset, tid, signal);
  return { tool: name, error: b.is_error === true, output: { text: clip.text, lines: clip.lines, shown: clip.shown, images: r.images }, masked: clip.masked };
}

/** Nazwa narzędzia z wywołania przed wynikiem (≤ 4 MiB wstecz); bez treści wejścia. */
async function toolName(file: TranscriptFile, offset: number, tid: string, signal?: AbortSignal): Promise<string> {
  const budget = newBudget(signal, 4 * 1024 * 1024, 300);
  for await (const l of file.backward(offset, budget)) {
    if (!l.bytes || !l.bytes.includes(tid)) continue;
    try {
      const o = JSON.parse(l.bytes.toString("utf8"));
      const b = blocks(isObj(o) && isObj(o.message) ? o.message.content : null).find((x) => x.type === "tool_use" && x.id === tid);
      if (b) { const n = str(b.name); return n.startsWith("mcp__") ? n.split("__").slice(1).join(" · ") : cleanLine(n, 60) || "Tool"; }
    } catch { /* dalej */ }
  }
  return "Tool";
}

// ── transcript.item ──

/** Pełna wiadomość `o<offset>` albo `o<offset>.<k>` (§3.6). null = nie ma takiej wiadomości. */
export async function readItem(file: TranscriptFile, offset: number, k: number, signal?: AbortSignal): Promise<{ text: string; cut?: number; masked: number } | null> {
  const budget = newBudget(signal);
  const first = await file.lineAt(offset, budget);
  if (!first?.bytes) return null;
  let o: unknown;
  try { o = JSON.parse(first.bytes.toString("utf8")); } catch { return null; }
  const evs = recordEvents(o).filter((e) => e.t !== "hidden" && e.t !== "result");
  // Indeks `k` liczy elementy rekordu jak przy składaniu strony (kroki jednej odpowiedzi to jeden element).
  const shaped: Ev[] = [];
  for (const e of evs) { if (e.t === "tool" && shaped[shaped.length - 1]?.t === "tool") continue; shaped.push(e); }
  const e = shaped[k];
  if (!e || (e.t !== "user" && e.t !== "agent")) return null;
  let raw = e.text;
  if (e.t === "agent" && e.mid !== null) {
    // Dalsze linie tej samej odpowiedzi (ten sam `message.id`), dopóki nie przerwie ich inny rekord rozmowy.
    let first = true;
    for await (const l of file.forward(offset, budget)) {
      if (first) { first = false; continue; }
      if (!l.bytes || !candidate(l.bytes)) continue;
      let r: unknown;
      try { r = JSON.parse(l.bytes.toString("utf8")); } catch { continue; }
      const re = recordEvents(r);
      if (re.some((x) => x.t === "user" || x.t === "note" || x.t === "tool")) break;
      const more = re.filter((x): x is Extract<Ev, { t: "agent" }> => x.t === "agent");
      if (more.length && more[0].mid !== e.mid) break;
      for (const m of more) raw += `\n\n${m.text}`;
      if (raw.length > MASK_INPUT_MAX) break;
    }
  }
  const m = maskSecrets(raw.length > MASK_INPUT_MAX ? raw.slice(0, MASK_INPUT_MAX) : raw);
  let text = cleanText(m.text, Number.MAX_SAFE_INTEGER);
  let cut = raw.length > MASK_INPUT_MAX ? raw.length - MASK_INPUT_MAX : 0;
  if (Buffer.byteLength(text) > ITEM_TEXT_MAX) {
    const kept = Buffer.from(text).subarray(0, ITEM_TEXT_MAX - 8).toString("utf8").replace(/�$/, "");
    cut += text.length - kept.length;
    text = kept;
  }
  return { text, ...(cut > 0 ? { cut } : {}), masked: m.hits };
}
