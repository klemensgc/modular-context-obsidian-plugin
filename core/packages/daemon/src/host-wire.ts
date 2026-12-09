/** Ramki NDJSON gniazda host.sock (krok 9): dekoder linii z limitem, kodowanie i walidatory
 *  ramek obu kierunków oraz sanityzacja faktów hosta. Używany przez demona (host-socket.ts)
 *  i przez plugin (dock-host-client.ts) — bez stanu globalnego, bez *Sync. */
import {
  ANY_PROJECT_ID_RE, HOST_CAPS, HOST_LINE_MAX_BYTES,
  type DaemonFrame, type HostCap, type HostCmdOp, type HostFrame, type HostHello, type HostTerminalFact,
} from "@mc/shared";
// Nowa stała protokołu spoza indeksu @mc/shared (indeks nie należy do WP1-C9) — import ścieżką modułu.
import { HOST_OSA_LIMITS } from "@mc/shared/src/dock/host-protocol";

export {
  HOST_PROTOCOL, HOST_LINE_MAX_BYTES, HOST_TIMING, HOST_RPC_TIMEOUT_MS, HOST_KEEPALIVE,
} from "@mc/shared";
export { HOST_OSA_LIMITS };

/** Dekoder strumienia NDJSON na Bufferach. Linia dłuższa niż limit → onOverflow i dekoder
 *  przestaje cokolwiek oddawać (połączenie i tak jest zamykane). */
export class NdjsonDecoder {
  private chunks: Buffer[] = [];
  private size = 0;
  private dead = false;

  constructor(
    private readonly onLine: (line: string) => void,
    private readonly onOverflow: () => void,
    private readonly maxBytes = HOST_LINE_MAX_BYTES,
  ) {}

  get overflowed(): boolean { return this.dead; }

  push(chunk: Buffer): void {
    if (this.dead) return;
    let start = 0;
    for (;;) {
      const nl = chunk.indexOf(10, start);
      if (nl === -1) break;
      const part = chunk.subarray(start, nl);
      if (this.size + part.length > this.maxBytes) return this.overflow();
      const line = this.size ? Buffer.concat([...this.chunks, part]).toString("utf8") : part.toString("utf8");
      this.chunks = [];
      this.size = 0;
      start = nl + 1;
      if (line.trim()) {
        try { this.onLine(line); } catch {}
        if (this.dead) return;
      }
    }
    const rest = chunk.subarray(start);
    if (!rest.length) return;
    if (this.size + rest.length > this.maxBytes) return this.overflow();
    this.chunks.push(Buffer.from(rest));
    this.size += rest.length;
  }

  private overflow(): void {
    this.dead = true;
    this.chunks = [];
    this.size = 0;
    this.onOverflow();
  }
}

export function encodeFrame(frame: HostFrame | DaemonFrame): string {
  return JSON.stringify(frame) + "\n";
}

function obj(v: unknown): v is Record<string, unknown> {
  return !!v && typeof v === "object" && !Array.isArray(v);
}

/** Ramka hosta z linii; null = zły JSON albo nieznany/niekompletny typ (ignorowane). Głębsza
 *  walidacja (token, pid, fakty) należy do host-socket.ts. */
export function parseHostFrame(line: string): HostFrame | null {
  let v: unknown;
  try { v = JSON.parse(line); } catch { return null; }
  if (!obj(v)) return null;
  if (v.t === "hello") return v as unknown as HostFrame;
  if (v.t === "facts") {
    if (typeof v.seq !== "number" || !Number.isFinite(v.seq) || !Array.isArray(v.terminals)) return null;
    return v as unknown as HostFrame;
  }
  if (v.t === "result") {
    if (typeof v.reqId !== "string" || typeof v.ok !== "boolean") return null;
    return v as unknown as HostFrame;
  }
  if (v.t === "pong") return typeof v.n === "number" && Number.isFinite(v.n) ? { t: "pong", n: v.n } : null;
  return null;
}

const CMD_OPS = new Set<HostCmdOp>(["lines", "type", "submit", "release", "cancel", "focus", "resume", "attach", "osa", "spawn", "keys"]);

/** Możliwości z hello (K0-67): tablica → znane wartości bez powtórzeń (reszta ignorowana); inny typ albo
 *  brak → undefined (stary host). Najwyżej 16 elementów jest oglądanych. */
export function sanitizeCaps(raw: unknown): HostCap[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: HostCap[] = [];
  for (const v of raw.slice(0, 16)) if ((HOST_CAPS as readonly unknown[]).includes(v) && !out.includes(v as HostCap)) out.push(v as HostCap);
  return out;
}

/** Powód odrzucenia argumentów polecenia `osa` (spec D5 v2 §9.2): `shape` = argv nie jest tablicą
 *  napisów w kształcie `osaArgs` (pary `-e <linia>`, potem opcjonalnie `--` i dane) albo napis ma NUL,
 *  `count` = więcej niż 64 elementy, `bytes` = łącznie ponad 64 KB (UTF-8), `timeout` = `timeoutMs`
 *  nie jest liczbą całkowitą 1…10 000. */
export type OsaArgsProblem = "shape" | "count" | "bytes" | "timeout";

/** Walidacja argumentów `osa` — ta sama po stronie demona (przed wysłaniem) i hosta (przed
 *  `osascript`). Kształt `osaArgs` zawęża kanał do skryptów podanych w `-e`: pierwszy element nigdy
 *  nie jest ścieżką pliku skryptu ani opcją `-l`. null = w granicach. */
export function osaArgsProblem(argv: unknown, timeoutMs: unknown): OsaArgsProblem | null {
  if (!Array.isArray(argv) || !argv.every((a) => typeof a === "string" && !a.includes("\0"))) return "shape";
  if (argv.length > HOST_OSA_LIMITS.maxArgs) return "count";
  let bytes = 0;
  for (const a of argv as string[]) bytes += Buffer.byteLength(a, "utf8");
  if (bytes > HOST_OSA_LIMITS.maxBytes) return "bytes";
  let i = 0;
  while (i < argv.length && argv[i] === "-e" && i + 1 < argv.length) i += 2;
  if (i === 0 || (i < argv.length && argv[i] !== "--")) return "shape";
  if (typeof timeoutMs !== "number" || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > HOST_OSA_LIMITS.maxTimeoutMs) return "timeout";
  return null;
}

/** Ramka demona z linii; null = zły JSON albo nieznany typ (ignorowane). */
export function parseDaemonFrame(line: string): DaemonFrame | null {
  let v: unknown;
  try { v = JSON.parse(line); } catch { return null; }
  if (!obj(v)) return null;
  if (v.t === "welcome") {
    if (typeof v.protocol !== "number" || typeof v.daemonInstanceId !== "string" || typeof v.httpPort !== "number") return null;
    return v as unknown as DaemonFrame;
  }
  if (v.t === "error") return typeof v.code === "string" ? (v as unknown as DaemonFrame) : null;
  if (v.t === "ping") return typeof v.n === "number" && Number.isFinite(v.n) ? { t: "ping", n: v.n } : null;
  if (v.t === "cmd") {
    if (typeof v.reqId !== "string" || typeof v.op !== "string" || !CMD_OPS.has(v.op as HostCmdOp) || !obj(v.args)) return null;
    if (v.op === "osa" && osaArgsProblem(v.args.argv, v.args.timeoutMs) !== null) return null;
    return v as unknown as DaemonFrame;
  }
  return null;
}

export const MAX_FACTS = 256;
const STATUSES = new Set(["working", "to-review", "dismissed", "waiting"]);
/** Glif terminala trafia na tablicy do innerHTML (origin 127.0.0.1:<port>), więc w demonie to
 *  granica procesu: BIAŁA lista elementów i atrybutów kształtu, wartości bez encji, dwukropka
 *  i cudzysłowów (xmlns tylko przestrzeń SVG). Wszystko inne → "" (tablica rysuje glif domyślny). */
const SVG_TAGS = new Set(["svg", "g", "path", "circle", "rect", "line", "polyline", "polygon", "ellipse"]);
const SVG_ATTRS = new Set([
  "xmlns", "width", "height", "viewbox", "fill", "fill-rule", "fill-opacity", "clip-rule", "opacity",
  "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray",
  "stroke-dashoffset", "stroke-opacity", "vector-effect", "class", "transform",
  "d", "cx", "cy", "r", "rx", "ry", "x", "y", "x1", "y1", "x2", "y2", "points",
]);
const SVG_NS = "http://www.w3.org/2000/svg";
const SVG_VALUE = /^[\w\s.,#%+\-()]*$/;
const SVG_TAG = /<(\/?)([a-zA-Z][\w-]*)((?:\s+[a-zA-Z][\w-]*\s*=\s*"[^"]*")*)\s*(\/?)>/y;
const SVG_ATTR = /\s+([a-zA-Z][\w-]*)\s*=\s*"([^"]*)"/g;

/** Glif SVG po białej liście; "" przy czymkolwiek spoza niej (tekst, komentarz, encja, obcy tag). */
export function sanitizeGlyphSvg(raw: string): string {
  const svg = raw.trim();
  if (!svg.startsWith("<svg")) return "";
  const stack: string[] = [];
  let i = 0;
  while (i < svg.length) {
    if (/\s/.test(svg[i])) { i++; continue; }
    SVG_TAG.lastIndex = i;
    const m = SVG_TAG.exec(svg);
    if (!m) return "";
    const [, close, rawName, attrs, selfClose] = m;
    const name = rawName.toLowerCase();
    if (!SVG_TAGS.has(name)) return "";
    if (close) {
      if (attrs || selfClose || stack.pop() !== name) return "";
    } else {
      for (const a of attrs.matchAll(SVG_ATTR)) {
        const key = a[1].toLowerCase();
        if (!SVG_ATTRS.has(key)) return "";
        if (key === "xmlns" ? a[2] !== SVG_NS : !SVG_VALUE.test(a[2])) return "";
      }
      if (!selfClose) stack.push(name);
    }
    i = SVG_TAG.lastIndex;
  }
  return stack.length === 0 ? svg : "";
}

const int = (v: unknown, min = -Infinity): number | null =>
  typeof v === "number" && Number.isInteger(v) && v >= min ? v : null;
const fin = (v: unknown): number | null => (typeof v === "number" && Number.isFinite(v) ? v : null);
const strOr = (v: unknown, max: number, fallback = ""): string => (typeof v === "string" ? v.slice(0, max) : fallback);

function escapeRe(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/** Wzorzec termId dopuszczony dla hosta: obsidian:<instancja>:<widok>:<terminal> albo app:<instancja>:<id>.
 *  Host `moduleone` nie ma terminali: wzorzec nie pasuje do niczego, więc każdy jego fakt odpada
 *  (ramka `facts` z pustą listą to zwykły sygnał życia). */
export function termIdPattern(app: HostHello["app"], instanceId: string): RegExp {
  if (app === "moduleone") return /(?!)/;
  const pre = `^${escapeRe(app)}:${escapeRe(instanceId)}:`;
  return new RegExp(app === "obsidian" ? `${pre}\\d{1,6}:\\d{1,7}$` : `${pre}[\\w-]{1,64}$`);
}

/** Fakt hosta po walidacji; null = fakt odpada (reszta ramki zostaje). Stringi przycięte,
 *  glyphSvg z białej listy SVG (inaczej ""), wherePrefix usunięty (ustawia go tylko HostRegistry). */
export function sanitizeFact(raw: unknown, termRe: RegExp): HostTerminalFact | null {
  if (!obj(raw)) return null;
  const termId = raw.termId;
  if (typeof termId !== "string" || !termRe.test(termId)) return null;
  const view = raw.view, slot = raw.slot;
  if (!obj(view) || !obj(slot)) return null;
  const vIndex = int(view.index, 0), vCount = int(view.count, 1);
  const termNo = int(slot.termNo, 0), sIndex = int(slot.index, 0), sCount = int(slot.count, 0);
  if (vIndex === null || vCount === null || termNo === null || sIndex === null || sCount === null) return null;
  const ptyPid = raw.ptyPid === null ? null : int(raw.ptyPid, 1);
  if (ptyPid === null && raw.ptyPid !== null) return null;
  let tracker: HostTerminalFact["tracker"] = null;
  if (obj(raw.tracker)) {
    const t = raw.tracker;
    if (typeof t.status !== "string" || !STATUSES.has(t.status)) return null;
    tracker = {
      status: t.status as NonNullable<HostTerminalFact["tracker"]>["status"],
      reason: typeof t.reason === "string" ? t.reason.slice(0, 200) : null,
      lastActivityAt: fin(t.lastActivityAt) ?? 0,
      stateChangedAt: fin(t.stateChangedAt) ?? 0,
    };
  } else if (raw.tracker !== null && raw.tracker !== undefined) return null;
  const glyph = typeof raw.glyphSvg === "string" ? raw.glyphSvg.slice(0, 8000) : "";
  const glyphSvg = sanitizeGlyphSvg(glyph);
  const bound = raw.boundSessionId;
  const fact: HostTerminalFact = {
    termId,
    view: { index: vIndex, count: vCount },
    slot: { termNo, index: sIndex, count: sCount },
    ptyPid,
    stdinWritable: raw.stdinWritable === true,
    cwd: typeof raw.cwd === "string" ? raw.cwd.slice(0, 4096) : null,
    name: strOr(raw.name, 200),
    nameLocked: raw.nameLocked === true,
    skill: typeof raw.skill === "string" ? raw.skill.slice(0, 200) : null,
    glyphSvg,
    active: raw.active === true,
    lastStdoutAt: fin(raw.lastStdoutAt) ?? 0,
    lastLine: strOr(raw.lastLine, 500),
    tracker,
    boundSessionId: typeof bound === "string" && /^[\w-]{1,128}$/.test(bound) ? bound : null,
    inputRev: int(raw.inputRev, 0) ?? 0,
    editorEmpty: raw.editorEmpty === true,
    sending: raw.sending === true,
    provider: raw.provider === "codex" ? "codex" : "claude",
  };
  if (typeof raw.focused === "boolean") fact.focused = raw.focused;
  // Znacznik projektu (K.6): wyłącznie p_/g_ + 8 hex; inaczej pole znika.
  if (typeof raw.projectId === "string" && ANY_PROJECT_ID_RE.test(raw.projectId)) fact.projectId = raw.projectId;
  // Tab panelu pluginu (kontrakt tabów widgetu, 14.11): tylko poprawny tabId; nazwa i pozycja przy nim.
  if (typeof raw.tabId === "string" && FACT_TAB_ID_RE.test(raw.tabId)) {
    fact.tabId = raw.tabId;
    fact.tabName = cleanFactTabName(raw.tabName, raw.tabId);
    const order = int(raw.tabOrder, 0);
    if (order !== null && order <= FACT_TAB_ORDER_MAX) fact.tabOrder = order;
  }
  return fact;
}

/** Identyfikator taba pluginu (`tabs-model.ts` TAB_ID_RE): `main` albo `t_` + 8 znaków [0-9a-z]. */
export const FACT_TAB_ID_RE = /^(?:main|t_[0-9a-z]{8})$/;
/** Nazwa taba w fakcie: najwyżej 15 punktów kodowych z „…” (plugin tnie sam; demon tylko pilnuje). */
export const FACT_TAB_NAME_MAX = 15;
const FACT_TAB_ORDER_MAX = 255;
const TAB_CONTROL_RE = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g;

/** Nazwa taba z faktu: bez znaków sterujących, białe znaki zwinięte, ≤ 15 punktów kodowych (twarde cięcie z „…”);
 *  pusta → „Main” dla `main`, inaczej „Tab” (jak `cleanTabName` pluginu). */
export function cleanFactTabName(raw: unknown, tabId: string): string {
  const s = (typeof raw === "string" ? raw.slice(0, 400) : "").replace(TAB_CONTROL_RE, " ").replace(/\s+/g, " ").trim();
  if (!s) return tabId === "main" ? "Main" : "Tab";
  const cps = Array.from(s);
  return cps.length > FACT_TAB_NAME_MAX ? cps.slice(0, FACT_TAB_NAME_MAX - 1).join("").trimEnd() + "…" : s;
}

/** Fakty z ramki: maks. MAX_FACTS, złe odpadają pojedynczo; drugi fakt z tym samym termId odpada. */
export function sanitizeFacts(list: unknown[], termRe: RegExp): HostTerminalFact[] {
  const out: HostTerminalFact[] = [];
  const seen = new Set<string>();
  for (const raw of list.slice(0, MAX_FACTS)) {
    const f = sanitizeFact(raw, termRe);
    if (!f || seen.has(f.termId)) continue;
    seen.add(f.termId);
    out.push(f);
  }
  return out;
}
