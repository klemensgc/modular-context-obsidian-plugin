/** Shim hooków tablicy agentów w Node (spec D5 v2 §6.3, K0-01, K0-15): port trybu `--observe`
 *  z `hooks/dock-hook.py` (DH). Osobny bundel `dist/dock-hook.cjs` (esbuild `SHIM_BUILD`), ten sam
 *  tekst osadzony w `dockd.cjs` jako moduł `mc:dock-hook-shim`. Uruchamia go wyłącznie launcher
 *  `<dir>/dock-hook.sh` (`src/hooks/launcher.ts`): `MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe
 *  --agent <a> --port <p>` → `"$N" "$S" "$@"`. Wyłącznie moduły `node:*`, bez importów z demona.
 *
 *  `--observe [--agent claude|codex] [--port N]`: czyta payload hooka ze stdin (≤ 512 KiB; nadmiar
 *  wyczytany i wyrzucony, bez EPIPE u agenta), przycina do białej listy pól (bez `prompt`,
 *  `tool_input`, `tool_response`, treści odpowiedzi), dokłada `mc_agent`, `mc_pid`, `mc_ppid`,
 *  `mc_env` i wysyła `POST /hook/observe` na 127.0.0.1. Odstępstwa od DH: O-11 — tylko `--observe`
 *  (`--decide` i stary tryb bez flagi kończą się 0 bez akcji; pole `mc_tty` pomijane, serwer czyta
 *  z pól shima tylko `mc_env`); O-12 — `ENV_KEYS` += `CLAUDE_CODE_ENTRYPOINT` (historia rutyn, K0-25).
 *
 *  Fail-open 1:1 z DH:203-226: każdy błąd (argumenty, zły JSON, brak tablicy, timeout) = wyjście 0,
 *  nigdy nic na stdout ani stderr — tablica nie może zmienić zachowania agenta.
 *
 *  `--wait` (tylko z `--observe --agent codex`, wpis PermissionRequest Codexa bez `async`): zgoda Codexa. Shim wysyła
 *  payload z `tool_input` na `POST /hook/decide`, czeka na odpowiedź usługi najwyżej WAIT_MS i wypisuje WYŁĄCZNIE
 *  decyzję w kształcie, który Codex przyjmuje (`allow` bez dodatków albo `deny` z komunikatem). Decyzja idzie na
 *  deskryptor 3, nie 1: launcher (wspólny z Claude Code) kieruje stdout node do `/dev/null`, a polecenie wpisu kończy
 *  się `--wait 3>&1`, więc powłoka Codexa łączy deskryptor 3 ze stdout haka. Deskryptor 3, który nie jest potokiem,
 *  gniazdem ani plikiem, = brak decyzji. Każda inna odpowiedź, błąd albo limit = nic: Codex pyta wtedy w swoim
 *  terminalu (nigdy zgoda z błędu). Gdy proces, który uruchomił shim (launcher), zniknie w trakcie czekania (Codex
 *  zabił hak), shim zrywa połączenie z usługą i kończy bez decyzji: usługa zdejmuje kartę. Inne zdarzenie albo
 *  nieczytelny payload z `--wait` = zwykła obserwacja.
 *
 *  Parser argumentów jak `argparse.parse_known_args` w DH: nieznane argumenty ignorowane, `--agent`
 *  spoza `claude|codex`, `--port` niebędący liczbą całkowitą, brak wartości, `--observe` razem z
 *  `--decide` → bez akcji; formy `--agent=x` i `--port=N` przyjęte, `--` kończy opcje. Świadomie
 *  bez skrótów argparse (`--obs`) — instalator zapisuje pełne nazwy. */
import { fstatSync, writeSync } from "node:fs";
import { request } from "node:http";

const MAX_BYTES = 512 * 1024;
const DEFAULT_PORT = 47823;
/** Pola payloadu przekazywane bez zmian (identyfikatory, nazwy, ścieżki), w kolejności DH:39-43. */
const OBSERVE_FIELDS = [
  "session_id", "hook_event_name", "cwd", "transcript_path", "permission_mode", "model", "source",
  "reason", "tool_name", "tool_use_id", "agent_id", "agent_type", "notification_type", "error",
  "turn_id", "stop_hook_active",
] as const;
/** Payload ponad limit (np. PostToolUse z dużym tool_response): z początku ratujemy tylko krótkie
 *  pola tekstowe najwyższego poziomu (DH:46); reszta przepada. */
const RESCUE_FIELDS = ["session_id", "hook_event_name", "tool_name", "tool_use_id", "cwd", "transcript_path", "turn_id"] as const;
const HEAD_CHARS = 160;
/** Zmienne środowiska przekazywane w `mc_env` (tylko niepuste); O-12: + `CLAUDE_CODE_ENTRYPOINT`. */
const ENV_KEYS = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM", "CLAUDE_CODE_ENTRYPOINT"] as const;
/** DH:155 `post(…, 0.3, 2)`: 0,3 s na połączenie, potem 2 s bezczynności gniazda. */
const CONNECT_TIMEOUT_MS = 300;
const READ_TIMEOUT_MS = 2000;

/** `--wait`: jak długo shim czeka na decyzję usługi (krócej niż limit haka w Codexie, `CODEX_WAIT_TIMEOUT` = 45 s;
 *  dłużej niż trzymanie po stronie usługi, `CODEX_HOLD_MS` = 30 s). `MC_DOCK_WAIT_MS` może go tylko skrócić. */
const WAIT_MS = 38_000;
/** Limit odpowiedzi usługi na `/hook/decide` (decyzja to kilkaset bajtów). */
const DECISION_MAX_BYTES = 64 * 1024;
/** Limit komunikatu odmowy przekazywanego Codexowi. */
const DENY_MESSAGE_MAX = 2000;
/** Deskryptor decyzji (`3>&1` w poleceniu wpisu). */
const DECISION_FD = 3;
/** Co ile shim sprawdza, czy launcher, który go uruchomił, jeszcze żyje. */
const PARENT_POLL_MS = 200;

type Agent = "claude" | "codex";
interface ShimArgs { observe: boolean; agent: Agent; port: number; wait: boolean }
type Json = Record<string, unknown>;

const hasOwn = (o: object, k: string) => Object.prototype.hasOwnProperty.call(o, k);
/** `isinstance(x, dict)` z Pythona: obiekt JSON, nie tablica. */
const isDict = (v: unknown): v is Json => typeof v === "object" && v !== null && !Array.isArray(v);

/** null = błąd argumentów (argparse `error` w DH:54-55 → `main` kończy bez akcji). */
function parseArgs(argv: string[]): ShimArgs | null {
  let observe = false;
  let decide = false;
  let wait = false;
  let agent: Agent = "claude";
  let port = DEFAULT_PORT;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--") break;
    const eq = arg.startsWith("--") ? arg.indexOf("=") : -1;
    const name = eq > 0 ? arg.slice(0, eq) : arg;
    if (name === "--wait") {
      // Tylko dokładne `--wait`; `--wait=x` jest dla shima Pythona nieznanym argumentem — tu też (bez czekania).
      if (eq < 0) wait = true;
      continue;
    }
    if (name === "--observe" || name === "--decide") {
      if (eq > 0) return null; // store_true z wartością
      if (name === "--observe") observe = true; else decide = true;
      continue;
    }
    if (name !== "--agent" && name !== "--port") continue; // nieznane: ignorowane (parse_known_args)
    let value: string;
    if (eq > 0) value = arg.slice(eq + 1);
    else {
      const next = argv[i + 1];
      // argparse bierze jako wartość także liczbę ujemną; inny argument od „-” = brak wartości.
      if (next === undefined || (next.startsWith("-") && !/^-\d+$/.test(next))) return null;
      value = next;
      i++;
    }
    if (name === "--agent") {
      if (value !== "claude" && value !== "codex") return null;
      agent = value;
    } else {
      const text = value.trim();
      if (!/^[+-]?\d+$/.test(text)) return null;
      port = Number(text);
    }
  }
  if (observe && decide) return null; // grupa wykluczająca się
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { observe, agent, port, wait };
}

/** Surowy początek stdin ≤ MAX_BYTES i czy ucięty; reszta wyczytana do końca i wyrzucona (DH:70-79). */
function readStdinHead(): Promise<{ head: Buffer; truncated: boolean }> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    const stdin = process.stdin;
    stdin.on("data", (chunk: Buffer) => {
      if (size > MAX_BYTES) return;
      chunks.push(chunk);
      size += chunk.length;
    });
    stdin.once("end", () => {
      const all = Buffer.concat(chunks);
      resolve(all.length > MAX_BYTES ? { head: all.subarray(0, MAX_BYTES), truncated: true } : { head: all, truncated: false });
    });
    stdin.once("error", reject);
  });
}

/** Pola z uciętego JSON-a: tylko proste napisy bez znaków ucieczki (DH:82-91). `(?<!\\)` — klucz
 *  poza napisem; flaga `u`, żeby `{1,4096}` liczyło punkty kodowe jak Python. */
function rescueFields(head: Buffer): Json {
  const text = new TextDecoder("utf-8").decode(head);
  const out: Json = {};
  for (const key of RESCUE_FIELDS) {
    const match = new RegExp(`(?<!\\\\)"${key}"\\s*:\\s*"([^"\\\\\\x00-\\x1f]{1,4096})"`, "u").exec(text);
    if (match) out[key] = match[1];
  }
  return out;
}

/** `len(s)` z Pythona: liczba punktów kodowych (para surogatów = 1). */
function codePointLength(s: string): number {
  let n = 0;
  for (const _ of s) n++;
  return n;
}

/** `s[:n]` z Pythona: pierwsze n punktów kodowych, bez rozcinania par surogatów. */
function codePointHead(s: string, n: number): string {
  let out = "";
  let i = 0;
  for (const ch of s) {
    if (i++ >= n) break;
    out += ch;
  }
  return out;
}

/** DH:103-126 bez `mc_tty` (O-11); kolejność kluczy jak w słowniku Pythona. */
function trimObserve(payload: Json, agent: Agent): Json {
  const out: Json = {};
  for (const key of OBSERVE_FIELDS) if (hasOwn(payload, key)) out[key] = payload[key];
  if (hasOwn(out, "error")) {
    const error = out.error;
    if (isDict(error)) {
      // Tylko klasa błędu — szczegóły bywają treścią odpowiedzi API.
      const kept: Json = {};
      for (const k of ["type", "name"]) if (hasOwn(error, k) && typeof error[k] === "string") kept[k] = error[k];
      out.error = kept;
    } else if (error !== null && typeof error !== "string") {
      delete out.error;
    }
  }
  const prompt = payload.prompt;
  if (typeof prompt === "string") out.prompt_chars = codePointLength(prompt);
  const message = payload.last_assistant_message;
  if (typeof message === "string") out.last_assistant_head = codePointHead(message, HEAD_CHARS);
  out.mc_agent = agent;
  out.mc_pid = process.pid;
  // Launcher ustawia MC_HOOK_PPID=$PPID (proces, który uruchomił hook; ppid node to `sh` launchera).
  const hookPpid = process.env.MC_HOOK_PPID ?? "";
  out.mc_ppid = /^[1-9]\d*$/.test(hookPpid) && Number.isSafeInteger(Number(hookPpid)) ? Number(hookPpid) : process.ppid;
  const env: Record<string, string> = {};
  for (const key of ENV_KEYS) {
    const value = process.env[key];
    if (value) env[key] = value;
  }
  if (Object.keys(env).length) out.mc_env = env;
  return out;
}

/** POST na 127.0.0.1 (DH:129-141): limit połączenia, potem limit bezczynności gniazda; odpowiedź
 *  wyczytana (≤ MAX_BYTES) i pominięta. Każdy błąd sieci = koniec bez akcji. */
function post(port: number, path: string, body: Buffer): Promise<void> {
  return new Promise((resolve) => {
    let settled = false;
    const finish = () => {
      if (settled) return;
      settled = true;
      clearTimeout(connectTimer);
      req.destroy();
      resolve();
    };
    const req = request({
      host: "127.0.0.1", port, path, method: "POST", agent: false,
      headers: { "Content-Type": "application/json", "X-MC-Dock": "1", "Content-Length": body.length },
    });
    const connectTimer = setTimeout(finish, CONNECT_TIMEOUT_MS);
    req.on("socket", (socket) => {
      const connected = () => {
        clearTimeout(connectTimer);
        socket.setTimeout(READ_TIMEOUT_MS, finish);
      };
      if (socket.connecting) socket.once("connect", connected); else connected();
    });
    req.on("response", (res) => {
      let size = 0;
      res.on("data", (chunk: Buffer) => { size += chunk.length; if (size > MAX_BYTES) finish(); });
      res.once("end", finish);
      res.once("error", finish);
      res.once("close", finish);
    });
    req.on("error", finish);
    req.end(body);
  });
}

async function observe(args: ShimArgs, input?: { head: Buffer; truncated: boolean }): Promise<void> {
  const { head, truncated } = input ?? await readStdinHead();
  // Bez ucięcia: ścisły UTF-8 (zły bajt = błąd jak UnicodeDecodeError), BOM zdejmowany jak utf-8-sig w json.loads.
  const payload: unknown = truncated ? rescueFields(head) : JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(head));
  if (!isDict(payload) || typeof payload.session_id !== "string") return;
  const body = Buffer.from(JSON.stringify(trimObserve(payload, args.agent)), "utf8");
  if (body.length > MAX_BYTES) return;
  await post(args.port, "/hook/observe", body);
}

/** Decyzja usługi → tekst dla Codexa albo null (brak decyzji). Przechodzi wyłącznie dokładny kształt
 *  `{hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow"}}}` albo to samo z
 *  `behavior: "deny"` i opcjonalnym `message`; dodatkowe pola (np. `updatedInput`) = brak decyzji. */
function codexDecision(out: unknown): string | null {
  const only = (o: Json, allowed: string[]) => Object.keys(o).every((k) => allowed.includes(k));
  if (!isDict(out) || !only(out, ["hookSpecificOutput"])) return null;
  const h = out.hookSpecificOutput;
  if (!isDict(h) || !only(h, ["hookEventName", "decision"]) || h.hookEventName !== "PermissionRequest") return null;
  const d = h.decision;
  if (!isDict(d)) return null;
  let decision: Json;
  if (d.behavior === "allow" && only(d, ["behavior"])) decision = { behavior: "allow" };
  else if (d.behavior === "deny" && only(d, ["behavior", "message"])) {
    const message = typeof d.message === "string" && d.message.trim() ? codePointHead(d.message.trim(), DENY_MESSAGE_MAX) : "Denied in modularOS.";
    decision = { behavior: "deny", message };
  } else return null;
  return JSON.stringify({ hookSpecificOutput: { hookEventName: "PermissionRequest", decision } });
}

/** POST /hook/decide i czekanie na odpowiedź (≤ waitMs od wysłania, ≤ DECISION_MAX_BYTES); null = brak odpowiedzi.
 *  Zmiana rodzica (launcher zabity, shim przejęty przez launchd) = null i zerwane połączenie. */
function postDecide(port: number, body: Buffer, waitMs: number): Promise<unknown> {
  return new Promise((resolve) => {
    let settled = false;
    const chunks: Buffer[] = [];
    let size = 0;
    const parent = process.ppid;
    const finish = (value: unknown) => {
      if (settled) return;
      settled = true;
      clearTimeout(connectTimer);
      clearTimeout(waitTimer);
      clearInterval(parentTimer);
      req.destroy();
      resolve(value);
    };
    const parentTimer = setInterval(() => { if (process.ppid !== parent || process.ppid === 1) finish(null); }, PARENT_POLL_MS);
    const req = request({
      host: "127.0.0.1", port, path: "/hook/decide", method: "POST", agent: false,
      headers: { "Content-Type": "application/json", "X-MC-Dock": "1", "Content-Length": body.length },
    });
    const connectTimer = setTimeout(() => finish(null), CONNECT_TIMEOUT_MS);
    const waitTimer = setTimeout(() => finish(null), waitMs);
    req.on("socket", (socket) => {
      const connected = () => clearTimeout(connectTimer);
      if (socket.connecting) socket.once("connect", connected); else connected();
    });
    req.on("response", (res) => {
      if (res.statusCode !== 200) { finish(null); return; }
      res.on("data", (chunk: Buffer) => {
        size += chunk.length;
        if (size > DECISION_MAX_BYTES) { finish(null); return; }
        chunks.push(chunk);
      });
      res.once("end", () => {
        try { finish(JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(chunks)))); }
        catch { finish(null); }
      });
      res.once("error", () => finish(null));
      res.once("close", () => finish(null));
    });
    req.on("error", () => finish(null));
    req.end(body);
  });
}

/** Zapis synchroniczny decyzji na DECISION_FD (process.exit zaraz po nim nie może uciąć decyzji). Deskryptor, który
 *  nie jest potokiem, gniazdem ani zwykłym plikiem (np. wewnętrzny deskryptor node, gdy polecenie nie ma `3>&1`), albo
 *  zmieniony rodzic = nic nie zapisane. */
function writeOut(text: string, parent: number): void {
  if (process.ppid !== parent || process.ppid === 1) return;
  try {
    const st = fstatSync(DECISION_FD);
    if (!st.isFIFO() && !st.isSocket() && !st.isFile()) return;
  } catch { return; }
  const buf = Buffer.from(text, "utf8");
  let off = 0;
  for (let tries = 0; off < buf.length && tries < 100; tries++) {
    try { off += writeSync(DECISION_FD, buf, off, buf.length - off); }
    catch (e) { if ((e as NodeJS.ErrnoException).code !== "EAGAIN") return; }
  }
}

/** `--wait`: zgoda Codexa przez usługę (opis w nagłówku pliku). */
async function waitDecision(args: ShimArgs): Promise<void> {
  const input = await readStdinHead();
  let payload: unknown = null;
  if (!input.truncated) {
    try { payload = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(input.head)); } catch { payload = null; }
  }
  if (!isDict(payload) || payload.hook_event_name !== "PermissionRequest" || typeof payload.session_id !== "string"
    || typeof payload.tool_name !== "string" || !isDict(payload.tool_input)) {
    await observe(args, input);
    return;
  }
  const body = Buffer.from(JSON.stringify({ ...trimObserve(payload, args.agent), tool_input: payload.tool_input }), "utf8");
  if (body.length > MAX_BYTES) { await observe(args, input); return; }
  const env = Number(process.env.MC_DOCK_WAIT_MS);
  const waitMs = Number.isFinite(env) && env >= 50 ? Math.min(env, WAIT_MS) : WAIT_MS;
  const parent = process.ppid;
  const text = codexDecision(await postDecide(args.port, body, waitMs));
  if (text) writeOut(text, parent);
}

async function main(argv: string[]): Promise<void> {
  const args = parseArgs(argv);
  if (!args || !args.observe) return; // O-11: --decide i tryb bez flagi — bez akcji
  if (args.wait && args.agent === "codex") await waitDecision(args);
  else await observe(args);
}

// Fail-open: kod 0 na każdej ścieżce, wyjątki i odrzucenia bez śladu na stdout/stderr (DH:221-226).
const quit = () => process.exit(0);
process.exitCode = 0;
process.on("uncaughtException", quit);
process.on("unhandledRejection", quit);
main(process.argv.slice(2)).then(quit, quit);
