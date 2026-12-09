/** Przyrost pliku sesji Codexa (`$CODEX_HOME/sessions/YYYY/MM/DD/rollout-…-<id>.jsonl`) w tej samej postaci, w jakiej
 *  Glauka czyta przyrost sesji Claude Code (`TranscriptIncrement`): skrót rozmowy od kursora i fakty wyczytane kodem.
 *
 *  Linia pliku to `{timestamp, ordinal, type, payload}`. Do skrótu trafiają wyłącznie:
 *  - wiadomości człowieka: `response_item` → `message` z rolą `user`, w której element treści ma rodzaj `user.text`
 *    (`internal_chat_message_metadata_passthrough.content_item_kinds`, ta sama pozycja co element `content`);
 *  - odpowiedzi agenta: `response_item` → `message` z rolą `assistant` (`output_text`), a gdy tura nie miała żadnej,
 *    `event_msg` → `task_complete.last_agent_message` (koniec tury);
 *  - nazwy narzędzi (`function_call`, `custom_tool_call`), bez argumentów i wyników; przerwanie tury.
 *  Wstrzyknięty kontekst (AGENTS.md, środowisko, instrukcje, skille), `session_meta` (identyfikatory konta i
 *  użytkownika, katalog), `world_state` (zatwierdzone polecenia), `turn_context` (poza nazwą modelu), liczniki tokenów
 *  i limity planu nigdy nie trafiają do skrótu ani do faktów.
 *
 *  Plik czytany jest jak plik sesji Claude Code: tylko zwykły plik (dowiązanie, potok nazwany i katalog = null), bez
 *  podążania za dowiązaniem, najwyżej okno ogona; linia dłuższa niż `lineMax` jest pomijana bez parsowania; niedokończona
 *  ostatnia linia zostaje na następny raz. */
import { constants } from "node:fs";
import { lstat, open, type FileHandle } from "node:fs/promises";
import { cursorValid, type TranscriptCursor, type TranscriptIncrement } from "./claude-agents";
import { strongSecretKinds } from "./journal-mask";

/** Okno czytania przyrostu (jak dla Claude Code). */
export const CODEX_WINDOW_BYTES = 600 * 1024;
/** Linia dłuższa niż tyle bajtów (definicje narzędzi, duże wyniki) jest pomijana bez parsowania. */
export const CODEX_LINE_MAX = 256 * 1024;
/** Początek pliku przeszukiwany w poszukiwaniu pierwszej wiadomości człowieka (przed nią stoją instrukcje i kontekst). */
export const CODEX_HEAD_BYTES = 512 * 1024;

export interface CodexReadOptions {
  /** false = bez szukania sekretów (liczenie tur). */
  secrets?: boolean;
  windowBytes?: number;
  lineMax?: number;
  headBytes?: number;
}

const URL_RE = /\bhttps?:\/\/[^\s<>"'`)\]]+/g;
const TOOL_NAME_RE = /^[\w.:-]{1,64}$/;
const MODEL_RE = /^[\w.:-]{1,100}$/;
/** Typy linii, które w ogóle warto parsować (sprawdzane w początku linii, przed JSON.parse). */
const HEAD_RE = /^\{[^{]{0,160}"type"\s*:\s*"(?:response_item|event_msg|turn_context)"/;

function oneLine(s: string, max: number): string {
  const t = s.replace(/\s+/g, " ").trim();
  return t.length > max ? t.slice(0, max - 1) + "…" : t;
}

/** Teksty człowieka z wiadomości: tylko elementy, których rodzaj na tej samej pozycji to `user.text`. Brak metadanych,
 *  rozjazd długości albo inny rodzaj = nie wiadomość człowieka (wstrzyknięty kontekst wygląda tak samo z roli). */
export function codexUserTexts(payload: any): string[] {
  if (!payload || payload.type !== "message" || payload.role !== "user" || !Array.isArray(payload.content)) return [];
  const kinds = payload.internal_chat_message_metadata_passthrough?.content_item_kinds;
  if (!Array.isArray(kinds) || kinds.length !== payload.content.length) return [];
  const out: string[] = [];
  payload.content.forEach((part: any, i: number) => {
    if (kinds[i] === "user.text" && part?.type === "input_text" && typeof part.text === "string" && part.text.trim()) out.push(part.text);
  });
  return out;
}

/** Teksty odpowiedzi agenta (`output_text`). */
function agentTexts(payload: any): string[] {
  if (!payload || payload.type !== "message" || payload.role !== "assistant" || !Array.isArray(payload.content)) return [];
  return payload.content.filter((p: any) => p?.type === "output_text" && typeof p.text === "string" && p.text.trim()).map((p: any) => p.text as string);
}

/** Otwarcie wyłącznie zwykłego pliku: dowiązanie, potok nazwany (open() bez pisarza by się zawiesił) i katalog = null. */
async function openRegular(file: string): Promise<{ fh: FileHandle; size: number; ino: number } | null> {
  let fh: FileHandle | null = null;
  try {
    const pre = await lstat(file);
    if (!pre.isFile()) return null;
    fh = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    const st = await fh.stat();
    if (!st.isFile() || st.ino !== pre.ino || st.dev !== pre.dev) { await fh.close().catch(() => undefined); return null; }
    return { fh, size: st.size, ino: Number(st.ino) };
  } catch {
    await fh?.close().catch(() => undefined);
    return null;
  }
}

/** Czytanie przyrostowe pliku sesji Codexa od `cursor` (karta agenta). Pierwsze czytanie, plik ucięty, inny i-węzeł albo
 *  przyrost dłuższy niż okno = od ogona okna (`reset`). null = pliku nie da się bezpiecznie przeczytać. */
export async function readCodexIncrement(file: string, cursor: TranscriptCursor | null, maxChars = 8000,
  opts: CodexReadOptions = {}): Promise<TranscriptIncrement | null> {
  const window = opts.windowBytes ?? CODEX_WINDOW_BYTES;
  const lineMax = opts.lineMax ?? CODEX_LINE_MAX;
  const scanSecrets = opts.secrets !== false;
  const h = await openRegular(file);
  if (!h) return null;
  const { fh, size, ino } = h;
  try {
    let reset = !cursorValid(cursor, { ino, size });
    let from = reset ? Math.max(0, size - window) : cursor!.offset;
    if (!reset && size - from > window) { reset = true; from = size - window; }
    const len = size - from;
    const buf = Buffer.alloc(len);
    let got = 0;
    while (got < len) {
      const { bytesRead } = await fh.read(buf, got, len - got, from + got);
      if (bytesRead <= 0) break;
      got += bytesRead;
    }
    let body = buf.subarray(0, got);
    let skip = 0;
    if (reset && from > 0) { const nl = body.indexOf(0x0a); skip = nl < 0 ? body.length : nl + 1; }
    const lastNl = body.lastIndexOf(0x0a);
    const end = lastNl < skip ? skip : lastNl + 1;
    const to = from + end;
    body = body.subarray(skip, end);
    const inc = condenseCodex(body, maxChars, lineMax, scanSecrets);
    let firstPrompt = "";
    if (reset) {
      const head = Buffer.alloc(Math.min(opts.headBytes ?? CODEX_HEAD_BYTES, size));
      const { bytesRead } = await fh.read(head, 0, head.length, 0).catch(() => ({ bytesRead: 0 }));
      const lines = splitLines(head.subarray(0, bytesRead), lineMax);
      // Ostatni kawałek bez `\n` może być ucięty: odpada.
      for (const line of lines.complete) {
        const v = parse(line);
        if (v?.type !== "response_item") continue;
        const texts = codexUserTexts(v.payload);
        if (!texts.length) continue;
        const raw = texts.join("\n");
        firstPrompt = oneLine(raw, 500);
        if (scanSecrets && strongSecretKinds(raw).length > 0) inc.secret = true;
        break;
      }
    }
    return { ...inc, from: reset && from > 0 ? from + skip : from, to, ino, reset, firstPrompt };
  } catch { return null; }
  finally { await fh.close().catch(() => undefined); }
}

/** Pełne linie bufora (bez ostatniego kawałka bez `\n`); linie ponad `lineMax` pominięte. */
function splitLines(b: Buffer, lineMax: number): { complete: string[] } {
  const out: string[] = [];
  let start = 0;
  for (;;) {
    const nl = b.indexOf(0x0a, start);
    if (nl < 0) break;
    if (nl - start <= lineMax && nl > start) out.push(b.toString("utf8", start, nl));
    start = nl + 1;
  }
  return { complete: out };
}

function parse(line: string): any {
  if (!HEAD_RE.test(line.slice(0, 200))) return null;
  try {
    const v = JSON.parse(line);
    return v && typeof v === "object" && v.payload && typeof v.payload === "object" ? v : null;
  } catch { return null; }
}

/** Linie JSONL Codexa → skrót (najnowsze zdarzenia w `maxChars`) + fakty. Sekrety szukane w pełnych tekstach przed
 *  skróceniem. Bufor musi kończyć się pełną linią. */
function condenseCodex(body: Buffer, maxChars: number, lineMax: number, scanSecrets: boolean): Omit<TranscriptIncrement, "from" | "to" | "ino" | "reset" | "firstPrompt"> {
  let secret = false;
  const scan = (t: string) => { if (scanSecrets && !secret && strongSecretKinds(t).length > 0) secret = true; };
  const out: string[] = [];
  const links: string[] = [], users: string[] = [];
  let prompts = 0, model = "";
  let agentInTurn = false;
  let fold: { name: string; n: number; idx: number } | null = null;
  const push = (line: string) => { out.push(line); fold = null; };
  const addLink = (u: string) => { const i = links.indexOf(u); if (i >= 0) links.splice(i, 1); links.unshift(u); if (links.length > 5) links.length = 5; };
  const agent = (ts: string, t: string) => {
    scan(t);
    push(`${ts}AGENT: ${oneLine(t, 600)}`);
    for (const u of t.match(URL_RE) ?? []) addLink(u.replace(/[?#].*$/, "").replace(/[.,;:]+$/, "").slice(0, 200));
    agentInTurn = true;
  };
  for (const line of splitLines(body, lineMax).complete) {
    const v = parse(line);
    if (!v) continue;
    const p = v.payload;
    const ts = typeof v.timestamp === "string" && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(v.timestamp) ? v.timestamp.slice(11, 16) + " " : "";
    if (v.type === "turn_context") {
      if (typeof p.model === "string" && MODEL_RE.test(p.model)) model = p.model;
      continue;
    }
    if (v.type === "event_msg") {
      if (p.type === "task_started") agentInTurn = false;
      else if (p.type === "task_complete") {
        if (!agentInTurn && typeof p.last_agent_message === "string" && p.last_agent_message.trim()) agent(ts, p.last_agent_message);
        agentInTurn = false;
      } else if (p.type === "turn_aborted") { push(`${ts}TURN STOPPED`); agentInTurn = false; }
      continue;
    }
    // response_item
    if (p.type === "message" && p.role === "user") {
      const texts = codexUserTexts(p);
      if (!texts.length) continue;
      const raw = texts.join("\n");
      scan(raw);
      const shown = oneLine(raw, 700);
      push(`${ts}USER: ${shown}`);
      prompts++;
      users.push(shown);
    } else if (p.type === "message" && p.role === "assistant") {
      for (const t of agentTexts(p)) agent(ts, t);
    } else if (p.type === "function_call" || p.type === "custom_tool_call") {
      const name = typeof p.name === "string" && TOOL_NAME_RE.test(p.name) ? p.name : "tool";
      const f = fold as { name: string; n: number; idx: number } | null;
      if (f && f.name === name) { f.n++; out[f.idx] = `${ts}TOOL ×${f.n}: ${name}`; }
      else { out.push(`${ts}TOOL: ${name}`); fold = { name, n: 1, idx: out.length - 1 }; }
    }
  }
  const kept: string[] = [];
  let used = 0;
  for (let i = out.length - 1; i >= 0; i--) {
    if (used + out[i].length + 1 > maxChars) break;
    used += out[i].length + 1;
    kept.push(out[i]);
  }
  kept.reverse();
  const skipped = out.length - kept.length;
  const text = kept.join("\n");
  return {
    text: (skipped > 0 ? `… ${skipped} earlier events omitted …\n` : "") + text,
    chars: text.length, prompts, files: [], commits: [], links, model, userText: users.join("\n").slice(-2000), secret,
  };
}

/** Wiadomości człowieka zapisane po kursorze (stan „N turns behind” karty Codexa). null = brak pliku. */
export async function codexPromptsSince(file: string, cursor: TranscriptCursor | null): Promise<number | null> {
  const inc = await readCodexIncrement(file, cursor, 0, { secrets: false });
  return inc ? inc.prompts : null;
}
